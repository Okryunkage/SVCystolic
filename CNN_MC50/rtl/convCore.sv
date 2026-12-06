`timescale 1ns/1ps

module convCore#(
	parameter int tile=8, inChannels=1, outChannels=32,
	parameter int inHeight=28, inWidth=28,
	parameter int kernelH=3, kernelW=3,
	parameter int strideH=1, strideW=1, padH=1, padW=1,
	parameter int dataWidth=8, wWidth=8, bWidth=8, accWidth=32,
	parameter int actWidth=8, requantShift=10, biasShift=0,
	parameter bit inSigned=1'b0,
	parameter int poolKernelSize=2, poolStride=2,

	parameter int convHeight  =((inHeight+2*padH-kernelH)/strideH)+1,
	parameter int convWidth   =((inWidth +2*padW-kernelW)/strideW)+1,

	parameter int outHeight   =((convHeight-poolKernelSize)/poolStride)+1,
	parameter int outWidth    =((convWidth -poolKernelSize)/poolStride)+1,

	parameter int numTile     =outChannels/tile,

	parameter int totalKSize  =inChannels *kernelH *kernelW,
	parameter int wDepth      =numTile*totalKSize,

	parameter int wAddrW      =(wDepth>1)? $clog2(wDepth) :1,
	parameter int bAddrW      =(numTile>1)?$clog2(numTile):1,

	parameter int termIdxW    =(totalKSize>1)?$clog2(totalKSize):1,

	parameter int outRowW     =(convHeight>1)?$clog2(convHeight):1,
	parameter int outColW     =(convWidth>1)?$clog2(convWidth):1,
	parameter int outDepth    =numTile*outHeight*outWidth,
	parameter int outAddrW    =(outDepth>1)?$clog2(outDepth):1)(
	//##################################################
	input       logic                                   clk, rst, start,
	input       logic [(outChannels-1):0]               channelMask,

	output wire logic                                   requestEnable,
	output wire logic [(termIdxW-1):0]                  requestTerm,
	output wire logic [(outRowW-1):0]                   requestRow,
	output wire logic [(outColW-1):0]                   requestColumn,

	input       logic                                   inValid,
	input       logic [(dataWidth-1):0]                 inData,

	input       logic signed [(tile-1):0][(wWidth-1):0] wdata,
	input       logic signed [(tile-1):0][(bWidth-1):0] bdata,

	output      logic [(wAddrW-1):0]                    waddr,
	output      logic [(bAddrW-1):0]                    baddr,

	output      logic                                   busy, done,
	output wire logic                                   outWriteEnable,
	output wire logic [(outAddrW-1):0]                  outWriteAddress,
	output wire logic [(actWidth-1):0]                  outData[0:(tile-1)]);
	//##################################################
	localparam int tileIdxW =(numTile>1)  ?$clog2(numTile)  :1;
	localparam int poolRowW =(outHeight>1)?$clog2(outHeight):1;
	localparam int poolColW =(outWidth>1) ?$clog2(outWidth) :1;

	typedef enum logic[3:0]
		{IDLE,BIAS_REQ,BIAS_WAIT0,BIAS_WAIT1,BIAS_LOAD,PIXEL_INIT,WEIGHT_RUN,WRITE_OUTPUT,WAIT_POOL} state_t;
	state_t state;

	//########################################
	//##         Progress  Counters         ##
	//########################################
	logic        [(tileIdxW-1):0]    tileIndex;//Current output-channel tile
	logic        [(termIdxW-1):0]    issueTerm,//Kernel term whose request is being sent this cycle
	                                 consumeTerm;//Kernel term whose response is being received (arrives 2 cycles after issue)
	logic        [(outRowW-1) :0]    outputRow;//Row of the conv output pixel being computed
	logic        [(outColW-1) :0]    outputCol;//Column of the conv output pixel
	logic        [(wAddrW-1)  :0]    wbaseAddr;//Base address of the current tile's weights.

	//########################################
	//##          Pipeline Control          ##
	//########################################
	logic        [1:0]               weightValid;//2-stage shift register tracking the 2-cycle read latency.
	logic                            issueDone;//Set once all totalKSize requests have been issued. Stops requestEnable.

	//########################################
	//##          Arithmetic  Data          ##
	//########################################
	logic signed [(accWidth-1):0]    biasValue[0:(tile-1)];//Per-lane bias, sign-extended to accWidth and shifted by biasShift. Loaded once per tile, reused for every pixel.
	logic signed [(accWidth-1):0]    accumulator[0:(tile-1)];//Per-lane MAC accumulator.
	logic        [(outChannels-1):0] channelMaskLatched;//A 0 bit forces that channel's output to zero.
	wire         [(actWidth-1):0]    quantizedData[0:(tile-1)];//Combinational output of requantUsign: accumulator scaled down (>> requantShift) and narrowed to actWidth.

	//########################################
	//##       Conv -> Pool interface       ##
	//########################################
	logic                            convValid;//One-cycle pulse: a conv output pixel is ready. Asserted only in WRITE_OUTPUT; feeds maxPool.inValid.
	logic        [(actWidth-1):0]    convData[0:(tile-1)];//Registered conv result per lane (quantizedData with channel mask applied), fed to maxPool.
	wire                             poolValid,//maxPool has produced one pooled output.
	                                 poolDone;//maxPool has finished all pooling for the current tile. Releases WAIT_POOL.
	wire         [(actWidth-1):0]    poolData[0:(tile-1)];//Pooled result per lane; passed straight to outData.
	logic        [(poolRowW-1):0]    poolRow;//Row of the pooled output being written.
	logic        [(poolColW-1):0]    poolCol;//Column of the pooled output.

	//########################################
	//##           LOOP  variable           ##
	//########################################
	integer                                 lane;//Loop index over the tile lanes in for-loops

	//########################################
	//##        MAC pipeline control        ##
	//########################################
	logic                                   macValid,//Stage-2 enable: operands were captured into inputRegister/weightRegister last cycle, so do a MAC this cycle.
		                                    macLast;//Marks that this MAC is for the final kernel term; after it, the FSM moves to WRITE_OUTPUT.

	//########################################
	//##     Stage-1 operand registers      ##
	//########################################
	logic        [(dataWidth-1):0]          inputRegister;//Input element captured from inData when weightValid[1] is set. One value, shared by all lanes.
	logic signed [(tile-1):0][(wWidth-1):0] weightRegister;//Packed weights for all tile lanes, captured from wdata in the same cycle as inputRegister.

	//########################################
	//##       Stage-2 MAC registers        ##
	//########################################
	localparam int productWidth =dataWidth+wWidth;//Full product width (enough for unsigned or signed input)

	logic signed [dataWidth:0]              inputValue;//inputRegister extended by 1bit to signed
	logic signed [(wWidth-1):0]             weightValue;//One lane's weight, pulled from weightRegister[lane] inside the loop.
	logic signed [(productWidth-1):0]       product;//inputValue*weightValue for the current lane.

	//##################################################
	function automatic logic signed[dataWidth:0] extendInput(input logic[(dataWidth-1):0] value);
	//automatic: a fresh copy of the arguments and return value for every call
		if(inSigned) extendInput ={value[dataWidth-1], value};
		else         extendInput ={1'b0, value};
	endfunction

	function automatic logic signed[(accWidth-1):0] extendBias(input logic[(bWidth-1):0] value);
	//Return accWidth so biasShift is applied before any truncation.
		extendBias ={{(accWidth-bWidth){value[bWidth-1]}}, value};
	endfunction

	requantUsign#(
		.number(tile),
		.inWidth(accWidth), .outWidth(actWidth),
		.shift(requantShift))
		uRequant(
		.inData(accumulator), .outData(quantizedData));

	maxPool#(
		.channels(tile), .inHeight(convHeight), .inWidth(convWidth),
		.dataWidth(actWidth), .kernelSize(poolKernelSize), .stride(poolStride))
		pool(
		.clk(clk), .rst(rst), .start(state==BIAS_REQ),
		.inValid(convValid), .inData(convData),
		.outValid(poolValid), .outData(poolData), .done(poolDone));

	//##################################################
	always_comb waddr         =wbaseAddr+wAddrW'(issueTerm);
	assign      requestEnable =(state==WEIGHT_RUN)&&(!issueDone)&&(!rst);
	assign      requestTerm   =issueTerm;
	assign      requestRow    =outputRow;
	assign      requestColumn =outputCol;

	//Tile-major words; the receiver commits writes on the rising clock edge.
	assign outWriteEnable  =poolValid && busy && !rst;
	assign outWriteAddress =outAddrW'((int'(tileIndex)*outHeight+int'(poolRow))*outWidth+int'(poolCol));
	for(genvar l=0; l<tile; l=l+1)begin:OUTPUT_LANES
		assign outData[l] =poolData[l];
	end

	//##################################################
	always_ff@(posedge clk)begin
		if(rst)begin
			state <=IDLE;
			{busy,done} <=2'b0;
			{baddr,tileIndex} <='0;
			{issueTerm,consumeTerm} <='0;
			{outputRow,outputCol} <='0;
			{wbaseAddr,weightValid} <='0;
			issueDone <=1'b0;
			{macValid,macLast} <='0;
			inputRegister <='0;
			weightRegister <='0;
			channelMaskLatched <='1;
			convValid <=0;
			{poolRow,poolCol} <='0;
			for(lane =0;lane<tile;lane++) {biasValue[lane],accumulator[lane],convData[lane]} <='0;
		end
		else begin
			{done,convValid} <=2'b00;
			macValid         <=1'b0;

			if(poolValid&&busy)begin //pooling output address
				if(poolCol==(outWidth-1))begin
					poolCol <='0;
					if(poolRow==(outHeight-1)) poolRow <='0;
					else                       poolRow <=poolRow+1'b1;
				end
				else poolCol <=poolCol+1'b1;
			end

			unique case(state)
				IDLE:begin
					busy <=1'b0;
					if(start)begin
						busy <=1'b1;
						channelMaskLatched <=channelMask;
						tileIndex <='0;
						{outputRow,outputCol} <='0;
						{wbaseAddr,baddr} <='0;
						state <=BIAS_REQ;
					end
				end

				BIAS_REQ:begin
					baddr <=tileIndex;
					{poolRow,poolCol} <='0;
					state <=BIAS_WAIT0;
				end

				BIAS_WAIT0: state <=BIAS_WAIT1;
				BIAS_WAIT1: state <=BIAS_LOAD;

				BIAS_LOAD:begin
					for(lane=0; lane<tile; lane++) biasValue[lane] <=extendBias(bdata[lane])<<<biasShift;
					state <=PIXEL_INIT;
				end

				PIXEL_INIT:begin
					for(lane=0; lane<tile; lane++) accumulator[lane] <=biasValue[lane];
					{issueTerm,consumeTerm,weightValid,issueDone,macValid,macLast} <='0;
					state <=WEIGHT_RUN;
				end

				WEIGHT_RUN:begin//2-staged to mitigate critical path
					weightValid <={weightValid[0],(!issueDone)};
					if(!issueDone)begin
						if(issueTerm==(totalKSize-1)) issueDone <=1'b1;
						else                          issueTerm <=issueTerm+1'b1;
					end
					//Stage 1: reader has already resolved coordinates, lane and padding.
					if(weightValid[1])begin
						inputRegister  <=inData;
						weightRegister <=wdata;
						macValid <=1'b1;
						macLast  <=(consumeTerm==(totalKSize-1));
						if(consumeTerm==(totalKSize-1)) weightValid <='0;
						else                            consumeTerm <=consumeTerm+1'b1;
					end
					//Stage 2: MAC the previous clock's registered operands.
					if(macValid)begin
						inputValue =extendInput(inputRegister);
						for(lane=0; lane<tile; lane++)begin
							weightValue =$signed(weightRegister[lane]);
							product     =inputValue*weightValue;
							accumulator[lane] <=accumulator[lane]+accWidth'(product);
						end
						if(macLast) state <=WRITE_OUTPUT;
					end
				end

				WRITE_OUTPUT:begin
					convValid <=1'b1;
					for(lane=0; lane<tile; lane++)begin
						if(channelMaskLatched[int'(tileIndex)*tile+lane]) convData[lane] <=quantizedData[lane];
						else                                             convData[lane] <='0;
					end
					if(outputCol !=(convWidth-1))begin
						outputCol <=outputCol+1'b1;
						state     <=PIXEL_INIT;
					end
					else if(outputRow !=(convHeight-1))begin
						outputCol <='0;
						outputRow <=outputRow+1'b1;
						state     <=PIXEL_INIT;
					end
					else state <=WAIT_POOL;
				end

				WAIT_POOL:if(poolDone)begin
					//The last pooled write (if present) commits on this same edge.
					if(tileIndex !=(numTile-1))begin
						tileIndex <=tileIndex+1'b1;
						{outputRow,outputCol} <='0;
						wbaseAddr <=wbaseAddr+wAddrW'(totalKSize);
						baddr <=tileIndex+1'b1;
						state <=BIAS_REQ;
					end
					else begin
						{busy,done}<=2'b01;
						state <=IDLE;
					end
				end
				default: state <=IDLE;
			endcase
		end
	end

	//##################################################
	`ifndef SYNTHESIS
	always@(posedge clk)begin
		if(!rst && state==WEIGHT_RUN && weightValid[1] && inValid!==1'b1)
			$fatal(1,"convCore requires a reader response exactly two clocks after each request");
	end
	initial begin
		if(tile<1 || outChannels<1 || outChannels%tile!=0)
			$fatal(1,"convCore requires complete output tiles");
		if(inChannels<1 || inHeight<1 || inWidth<1 || kernelH<1 || kernelW<1 ||
			strideH<1 || strideW<1 || padH<0 || padW<0 ||
			poolKernelSize<1 || poolStride<1 || convHeight<poolKernelSize || convWidth<poolKernelSize)
			$fatal(1,"Invalid convCore dimensions");
		if(accWidth<dataWidth+wWidth+$clog2(totalKSize)+1 || bWidth+biasShift>accWidth)
			$fatal(1,"Invalid convCore arithmetic widths");
	end
	`endif
endmodule