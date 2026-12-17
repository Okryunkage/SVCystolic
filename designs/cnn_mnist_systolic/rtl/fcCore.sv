`timescale 1ns/1ps

//FC core with overlapped input/weight reads, operand capture, and MAC.
//Both responses must arrive exactly two clocks after each request; there is no backpressure.
//The reader maps logical channel-major indices to packed feature-map words.
module fcCore#(
	parameter int tile=5, inNum=784, outNum=10,
	parameter int dataWidth=8, wWidth=8, bWidth=8, accWidth=32,
	parameter int biasShift=0,
	parameter bit inSigned=1'b0,

	parameter int numTile =(outNum+tile-1)/tile,
	parameter int wDepth  =numTile*inNum,

	parameter int wAddrW  =(wDepth>1) ?$clog2(wDepth) :1,
	parameter int bAddrW  =(numTile>1)?$clog2(numTile):1,
	parameter int indexW  =(inNum>1)  ?$clog2(inNum)  :1)(
	//##################################################
	input       logic                        clk, rst, start,

	output wire logic                        requestEnable,
	output wire logic [(indexW-1):0]         requestIndex,

	input       logic                        inValid,
	input       logic [(dataWidth-1):0]      inData,

	input       logic signed[(wWidth-1):0]   wdata[0:(tile-1)],
	input       logic signed[(bWidth-1):0]   bdata[0:(tile-1)],

	output      logic [(wAddrW-1):0]         waddr,
	output      logic [(bAddrW-1):0]         baddr,

	output      logic                        busy, done,
	output      logic signed[(accWidth-1):0] outData[0:(outNum-1)]);
	//##################################################
	localparam int tileIdxW =(numTile>1)?$clog2(numTile):1;

	typedef enum logic[3:0]
		{IDLE,BIAS_REQ,BIAS_WAIT0,BIAS_WAIT1,BIAS_LOAD,WEIGHT_RUN,WRITE_RESULT,FINISH} state_t;
	state_t state;

	//########################################
	//##         Progress  Counters         ##
	//########################################
	logic        [(tileIdxW-1):0]    tileIndex;//Current output-neuron tile (neurons tileIndex*tile .. +tile-1)
	logic        [(indexW-1)  :0]    issueTerm,//Input index whose request is being sent this cycle
	                                 consumeTerm;//Input index whose response is being received (arrives 2 cycles after issue)
	logic        [(wAddrW-1)  :0]    wbaseAddr;//Base address of the current tile's weights. Steps by inNum per tile.

	//########################################
	//##          Pipeline Control          ##
	//########################################
	logic        [1:0]               weightValid;//2-stage shift register tracking the 2-cycle read latency.
	logic                            issueDone;//Set once all inNum requests have been issued. Stops requestEnable.

	//########################################
	//##          Arithmetic  Data          ##
	//########################################
	logic signed [(accWidth-1):0]    accumulator[0:(tile-1)];//Per-lane MAC accumulator. Starts at the bias, then sums input*weight over all inputs.

	//########################################
	//##           LOOP  variable           ##
	//########################################
	integer                          lane;//Loop index over the tile lanes in for-loops

	//########################################
	//##        MAC pipeline control        ##
	//########################################
	logic                            macValid,//Stage-2 enable: operands were captured last cycle, so do a MAC this cycle.
		                             macLast;//Marks the MAC for the final input; after it, the FSM moves to WRITE_RESULT.

	//########################################
	//##     Stage-1 operand registers      ##
	//########################################
	logic        [(dataWidth-1):0]   inputRegister;//Input element captured from inData when weightValid[1] is set. One value, shared by all lanes.
	logic signed [(wWidth-1):0]      weightRegister[0:(tile-1)];//Per-lane weights, captured from wdata in the same cycle as inputRegister.

	//########################################
	//##       Stage-2 MAC registers        ##
	//########################################
	localparam int productWidth =dataWidth+wWidth;//Full product width (enough for unsigned or signed input)

	logic signed [dataWidth:0]          inputValue;//inputRegister extended by 1 bit to signed
	logic signed [(wWidth-1):0]         weightValue;//One lane's weight, pulled from weightRegister[lane] inside the loop.
	logic signed [(productWidth-1):0]   product;//inputValue*weightValue for the current lane.

	//##################################################
	function automatic logic signed[dataWidth:0] extendInput(input logic[(dataWidth-1):0] value);
	//automatic: a fresh copy of the arguments and return value for every call
		if(inSigned) extendInput ={value[dataWidth-1], value};
		else         extendInput ={1'b0, value};
	endfunction

	function automatic logic signed[(accWidth-1):0] extendBias(input logic[(bWidth-1):0] value);
		extendBias ={{(accWidth-bWidth){value[bWidth-1]}}, value};
	endfunction

	//##################################################
	always_comb begin
		waddr =wbaseAddr+wAddrW'(issueTerm);
		baddr =bAddrW'(tileIndex);
	end
	assign requestEnable =(state==WEIGHT_RUN)&&(!issueDone)&&(!rst);
	assign requestIndex  =issueTerm;

	//##################################################
	always_ff@(posedge clk)begin
		if(rst)begin
			state <=IDLE;
			{busy,done} <=2'b0;
			tileIndex <='0;
			{issueTerm,consumeTerm} <='0;
			{wbaseAddr,weightValid} <='0;
			issueDone <=1'b0;
			{macValid,macLast} <='0;
			inputRegister <='0;
			for(lane=0; lane<tile; lane++) {weightRegister[lane],accumulator[lane]} <='0;
			for(int n=0; n<outNum; n++) outData[n] <='0;
		end
		else begin
			done     <=1'b0;
			macValid <=1'b0;

			unique case(state)
				IDLE:begin
					busy <=1'b0;
					if(start)begin
						busy <=1'b1;
						tileIndex <='0;
						wbaseAddr <='0;
						state <=BIAS_REQ;
					end
				end

				//baddr follows tileIndex combinationally; wait out the 2-cycle bias read.
				BIAS_REQ:   state <=BIAS_WAIT0;
				BIAS_WAIT0: state <=BIAS_WAIT1;
				BIAS_WAIT1: state <=BIAS_LOAD;

				BIAS_LOAD:begin
					for(lane=0; lane<tile; lane++) accumulator[lane] <=extendBias(bdata[lane])<<<biasShift;
					{issueTerm,consumeTerm,weightValid,issueDone,macValid,macLast} <='0;
					state <=WEIGHT_RUN;
				end

				WEIGHT_RUN:begin//2-staged to mitigate critical path
					weightValid <={weightValid[0],(!issueDone)};
					if(!issueDone)begin
						if(issueTerm==(inNum-1)) issueDone <=1'b1;
						else                    issueTerm  <=issueTerm+1'b1;
					end
					//Stage 1: capture the aligned input and weights before the multiply/add path.
					if(weightValid[1])begin
						inputRegister  <=inData;
						weightRegister <=wdata;
						macValid <=1'b1;
						macLast  <=(consumeTerm==(inNum-1));
						if(consumeTerm==(inNum-1)) weightValid <='0;
						else                      consumeTerm  <=consumeTerm+1'b1;
					end
					//Stage 2: MAC the previous clock's registered operands.
					if(macValid)begin
						inputValue =extendInput(inputRegister);
						for(lane=0; lane<tile; lane++)begin
							weightValue =weightRegister[lane];
							product     =inputValue*weightValue;
							accumulator[lane] <=accumulator[lane]+accWidth'(product);
						end
						if(macLast) state <=WRITE_RESULT;//Drain the final MAC, not merely the final response.
					end
				end

				WRITE_RESULT:begin
					//The last tile may be partial when outNum is not a multiple of tile.
					for(lane=0; lane<tile; lane++)
						if(int'(tileIndex)*tile+lane<outNum)
							outData[int'(tileIndex)*tile+lane] <=accumulator[lane];
					if(tileIndex==(numTile-1)) state <=FINISH;
					else begin
						tileIndex <=tileIndex+1'b1;
						wbaseAddr <=wbaseAddr+wAddrW'(inNum);
						state     <=BIAS_REQ;
					end
				end

				FINISH:begin
					{busy,done} <=2'b01;
					state <=IDLE;
				end

				default: state <=IDLE;
			endcase
		end
	end
endmodule