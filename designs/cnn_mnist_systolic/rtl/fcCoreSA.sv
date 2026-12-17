`timescale 1ns/1ps

//FC core on the shared weight-stationary systolic array (same result as fcCore, bit-exact).
//
//Mapping: array row r  = input index chunk*rows+r (rows consecutive inputs per chunk)
//         array column = output neuron tileIndex*tile+column (columns tile..arrayCols-1 stay zero)
//One chunk = one "pixel" of the array: rows inputs in, tile column sums out.
//
//Every clock one input index is requested from fcInputReader and one weight word from paramMEM
//(same layout and 2-clock latency as fcCore). Both responses arrive together:
//  - the input goes to inputStage[row]; after the last row the chunk enters the array
//  - the weight row waits weightDelay clocks and is then loaded into the array, just before
//    this chunk reaches that row and just after the previous chunk has left it
//So weights are replaced while the array keeps running: one chunk every rows clocks,
//tile MACs per clock, the same rate as fcCore (both are limited by one weight word per clock).
//Column sums are added to the bias in accumulator[]; outData is written once per tile.
module fcCoreSA#(
	parameter int tile=5, inNum=784, outNum=10,
	parameter int dataWidth=8, wWidth=8, bWidth=8, accWidth=32,
	parameter int biasShift=0,
	parameter bit inSigned=1'b0,

	parameter int rows=9, arrayCols=8,//Shared systolic array size
	parameter int arrayDataWidth =dataWidth+1,
	parameter int psumWidth  =arrayDataWidth+1+wWidth+((rows>1)?$clog2(rows):0)+1,//Must match the shared array
	parameter int rowIdxW    =(rows>1)?$clog2(rows):1,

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
	output      logic signed[(accWidth-1):0] outData[0:(outNum-1)],

	//Shared systolic array (rows x arrayCols)
	output wire logic                                        arrayWeightLoad,
	output wire logic [(rowIdxW-1):0]                        arrayWeightRow,
	output wire logic signed [(arrayCols-1):0][(wWidth-1):0] arrayWeightData,
	output wire logic                                        arrayInValid,
	output wire logic signed [(arrayDataWidth-1):0]          arrayInData[0:(rows-1)],
	input       logic                                        arrayOutValid,//Only while this core owns the array
	input       logic signed [(psumWidth-1):0]               arrayOutData[0:(arrayCols-1)]);
	//##################################################
	localparam int tileIdxW    =(numTile>1)?$clog2(numTile):1;
	localparam int chunks      =(inNum+rows-1)/rows;//Array pixels per tile (the last one may be partial)
	localparam int totalTerms  =chunks*rows;//Requests per tile, including the zero padding of the last chunk
	localparam int termW       =(totalTerms>1)?$clog2(totalTerms):1;
	localparam int chunkW      =(chunks>1)?$clog2(chunks):1;
	localparam int weightDelay =rows-1;//Clocks between a weight response and its load (see header)

	typedef enum logic[3:0]
		{IDLE,BIAS_REQ,BIAS_WAIT0,BIAS_WAIT1,BIAS_LOAD,WEIGHT_RUN,WRITE_RESULT,FINISH} state_t;
	state_t state;

	//########################################
	//##         Progress  Counters         ##
	//########################################
	logic        [(tileIdxW-1):0]    tileIndex;//Current output-neuron tile (neurons tileIndex*tile .. +tile-1)
	logic        [(termW-1)   :0]    issueTerm;//Input index whose request is being sent this cycle (>=inNum: padding)
	logic        [(rowIdxW-1) :0]    issueRow;//issueTerm%rows: array row of that input
	logic        [(wAddrW-1)  :0]    wbaseAddr;//Base address of the current tile's weights. Steps by inNum per tile.
	logic        [(chunkW-1)  :0]    outCount;//Array outputs (chunks) accumulated for this tile

	//########################################
	//##          Pipeline Control          ##
	//########################################
	logic        [1:0]               weightValid;//2-stage shift register tracking the 2-cycle read latency.
	logic                            issueDone;//Set once all totalTerms requests have been issued.
	logic        [1:0]               termPIP;//Request was a real input (not padding), 2-stage
	logic        [(rowIdxW-1):0]     rowPIP[0:1];//Array row travelling with the request

	//########################################
	//##          Arithmetic  Data          ##
	//########################################
	logic signed [(accWidth-1):0]    accumulator[0:(tile-1)];//Per-lane accumulator. Starts at the bias, then adds every chunk's column sum.

	//########################################
	//##          Array input side          ##
	//########################################
	logic signed [(arrayDataWidth-1):0] inputStage[0:(rows-1)];//Inputs of the chunk being collected, one per row
	logic                               pixelValid;//inputStage holds a complete chunk: send it into the array this clock
	logic        [(weightDelay-1):0]    delayValid;//Weight rows waiting to be loaded
	logic        [(rowIdxW-1):0]        delayRow[0:(weightDelay-1)];
	logic signed [(arrayCols-1):0][(wWidth-1):0] delayWeight[0:(weightDelay-1)];
	logic signed [(arrayCols-1):0][(wWidth-1):0] responseWeight;//wdata padded to arrayCols (zero for padding inputs)

	//##################################################
	function automatic logic signed[(arrayDataWidth-1):0] extendInput(input logic[(dataWidth-1):0] value);
		if(inSigned) extendInput =arrayDataWidth'($signed(value));
		else         extendInput =arrayDataWidth'(value);
	endfunction

	function automatic logic signed[(accWidth-1):0] extendBias(input logic[(bWidth-1):0] value);
		extendBias ={{(accWidth-bWidth){value[bWidth-1]}}, value};
	endfunction

	function automatic logic signed[(accWidth-1):0] extendPsum(input logic signed[(psumWidth-1):0] value);
		extendPsum ={{(accWidth-psumWidth){value[psumWidth-1]}}, value};
	endfunction

	//##################################################
	always_comb begin
		//Padding requests (issueTerm>=inNum) keep the last real address; their weights are zeroed below.
		if(int'(issueTerm)<inNum) waddr =wbaseAddr+wAddrW'(issueTerm);
		else                      waddr =wbaseAddr+wAddrW'(inNum-1);
		baddr =bAddrW'(tileIndex);
		for(int column=0; column<arrayCols; column++)
			responseWeight[column] =(column<tile && termPIP[1])?wdata[column]:'0;
	end
	assign requestEnable =(state==WEIGHT_RUN)&&(!issueDone)&&(int'(issueTerm)<inNum)&&(!rst);
	assign requestIndex  =indexW'(issueTerm);

	//Shared array connection
	assign arrayWeightLoad =delayValid[weightDelay-1] && !rst;
	assign arrayWeightRow  =delayRow[weightDelay-1];
	assign arrayWeightData =delayWeight[weightDelay-1];
	assign arrayInValid    =pixelValid && !rst;
	for(genvar r=0; r<rows; r=r+1)begin:ARRAY_INPUT
		assign arrayInData[r] =inputStage[r];
	end

	//##################################################
	//Weight delay line and chunk collection: run whenever responses arrive.
	always_ff@(posedge clk)begin
		if(rst)begin
			{delayValid,pixelValid} <='0;
			for(int d=0; d<weightDelay; d++) {delayRow[d],delayWeight[d]} <='0;
			for(int r=0; r<rows; r++) inputStage[r] <='0;
		end
		else begin
			pixelValid <=1'b0;
			delayValid <={delayValid[(weightDelay-2):0],(weightValid[1] && state==WEIGHT_RUN)};
			delayRow[0]    <=rowPIP[1];
			delayWeight[0] <=responseWeight;
			for(int d=1; d<weightDelay; d++)begin
				delayRow[d]    <=delayRow[d-1];
				delayWeight[d] <=delayWeight[d-1];
			end
			if(weightValid[1] && state==WEIGHT_RUN)begin
				inputStage[rowPIP[1]] <=termPIP[1]?extendInput(inData):'0;
				if(int'(rowPIP[1])==rows-1) pixelValid <=1'b1;//Chunk complete: enters the array next clock
			end
		end
	end

	always_ff@(posedge clk)begin
		if(rst)begin
			state <=IDLE;
			{busy,done} <=2'b0;
			tileIndex <='0;
			{issueTerm,issueRow,issueDone,outCount} <='0;
			{wbaseAddr,weightValid,termPIP} <='0;
			{rowPIP[0],rowPIP[1]} <='0;
			for(int lane=0; lane<tile; lane++) accumulator[lane] <='0;
			for(int n=0; n<outNum; n++) outData[n] <='0;
		end
		else begin
			done <=1'b0;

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
					for(int lane=0; lane<tile; lane++) accumulator[lane] <=extendBias(bdata[lane])<<<biasShift;
					{issueTerm,issueRow,issueDone,weightValid,termPIP,outCount} <='0;
					state <=WEIGHT_RUN;
				end

				WEIGHT_RUN:begin
					//Requests: one input index and one weight word per clock, padding included.
					weightValid <={weightValid[0],(!issueDone)};
					termPIP     <={termPIP[0],(!issueDone && int'(issueTerm)<inNum)};
					rowPIP[0]   <=issueRow;
					rowPIP[1]   <=rowPIP[0];
					if(!issueDone)begin
						if(int'(issueTerm)==totalTerms-1) issueDone <=1'b1;
						else                              issueTerm <=issueTerm+1'b1;
						if(int'(issueRow)==rows-1) issueRow <='0;
						else                       issueRow <=issueRow+1'b1;
					end
					//Array outputs: add each chunk's column sums to the accumulators.
					if(arrayOutValid)begin
						for(int lane=0; lane<tile; lane++) accumulator[lane] <=accumulator[lane]+extendPsum(arrayOutData[lane]);
						if(int'(outCount)==chunks-1) state <=WRITE_RESULT;
						else                         outCount <=outCount+1'b1;
					end
				end

				WRITE_RESULT:begin
					//The last tile may be partial when outNum is not a multiple of tile.
					for(int lane=0; lane<tile; lane++)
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

	//##################################################
	`ifndef SYNTHESIS
	always@(posedge clk)begin
		if(!rst && termPIP[1] && weightValid[1] && inValid!==1'b1)
			$fatal(1,"fcCoreSA requires a two-clock input response");
		if(!rst && arrayOutValid && state!=WEIGHT_RUN)
			$fatal(1,"fcCoreSA received an array output outside WEIGHT_RUN");
	end
	initial begin
		if(tile<1 || tile>arrayCols || rows<2 || inNum<1 || outNum<1)
			$fatal(1,"Invalid fcCoreSA parameters");
		if(arrayDataWidth<dataWidth+1 || accWidth<psumWidth+$clog2(chunks)+1 || bWidth+biasShift>accWidth)
			$fatal(1,"Invalid fcCoreSA arithmetic widths");
	end
	`endif
endmodule
