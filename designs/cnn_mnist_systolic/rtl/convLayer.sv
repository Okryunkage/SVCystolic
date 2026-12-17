`timescale 1ns/1ps

//Conv layer on a weight-stationary systolic array (same arithmetic as convCore, bit-exact).
//The array (cialEEngine) is NOT inside this module: it is shared with the other layers and connected
//through the array* ports. Data goes to it as raw 8-bit values with arrayInUnsigned=!inSigned.
//This layer always uses weight bank 0 and loads the next pass only after the array is empty.
//
//Array:  rows =kernelH*kernelW (one kernel position per row), cols =tile (one output channel per column).
//Pass:   one (output tile, input channel) pair.
//          1. load the tile's weights for this input channel into the array (one row per clock)
//          2. convWindow streams the channel and feeds one 3x3 window (=one conv pixel) per clock
//          3. each pixel leaves the array as tile column sums and is accumulated into the psum buffer
//Tile:   inChannels passes. Pass 0 starts from the bias, the last pass sends
//        requant -> channel mask -> maxPool -> feature memory, exactly like convCore.
//
//Differences from convCore at the ports:
//  - Reads the feature memory directly in raster order (no convInputReader in front of it).
//  - Same paramMEM layout and 2-clock latency, but waddr walks one input channel's kernel terms per pass.
//  - Only stride 1 with "same" padding ((kernel-1)/2) is supported.
module convLayer#(
	parameter int tile=8, inChannels=1, outChannels=32,
	parameter int inHeight=28, inWidth=28,
	parameter int kernelH=3, kernelW=3,
	parameter int strideH=1, strideW=1, padH=1, padW=1,
	parameter int inputLanes=1,//Channels packed in one feature-memory word
	parameter int dataWidth=8, wWidth=8, bWidth=8, accWidth=32,
	parameter int actWidth=8, requantShift=10, biasShift=0,
	parameter bit inSigned=1'b0,
	parameter int poolKernelSize=2, poolStride=2,

	parameter int convHeight  =((inHeight+2*padH-kernelH)/strideH)+1,
	parameter int convWidth   =((inWidth +2*padW-kernelW)/strideW)+1,

	parameter int outHeight   =((convHeight-poolKernelSize)/poolStride)+1,
	parameter int outWidth    =((convWidth -poolKernelSize)/poolStride)+1,

	parameter int numTile     =outChannels/tile,
	parameter int rows        =kernelH*kernelW,//Systolic array rows = kernel terms of one input channel

	parameter int totalKSize  =inChannels *kernelH *kernelW,
	parameter int wDepth      =numTile*totalKSize,

	parameter int wAddrW      =(wDepth>1)? $clog2(wDepth) :1,
	parameter int bAddrW      =(numTile>1)?$clog2(numTile):1,

	parameter int memoryDepth =((inChannels+inputLanes-1)/inputLanes)*inHeight*inWidth,
	parameter int readAddrW   =(memoryDepth>1)?$clog2(memoryDepth):1,

	parameter int outDepth    =numTile*outHeight*outWidth,
	parameter int outAddrW    =(outDepth>1)?$clog2(outDepth):1,

	parameter int psumWidth   =dataWidth+wWidth+1+((rows>1)?$clog2(rows):0)+1,//Must match cialEEngine
	parameter int rowIdxW     =(rows>1)?$clog2(rows):1)(
	//##################################################
	input       logic                                   clk, rst, start,
	input       logic [(outChannels-1):0]               channelMask,

	output wire logic                                   readEnable,
	output wire logic [(readAddrW-1):0]                 readAddress,
	input       logic                                   readValid,
	input       logic [(dataWidth-1):0]                 readData[0:(inputLanes-1)],

	input       logic signed [(tile-1):0][(wWidth-1):0] wdata,
	input       logic signed [(tile-1):0][(bWidth-1):0] bdata,

	output      logic [(wAddrW-1):0]                    waddr,
	output      logic [(bAddrW-1):0]                    baddr,

	output      logic                                   busy, done,
	output wire logic                                   outWriteEnable,
	output wire logic [(outAddrW-1):0]                  outWriteAddress,
	output wire logic [(actWidth-1):0]                  outData[0:(tile-1)],

	//Shared systolic array (rows x tile columns)
	output wire logic                                   arrayWeightLoad,
	output wire logic [(rowIdxW-1):0]                   arrayWeightRow,
	output wire logic signed [(tile-1):0][(wWidth-1):0] arrayWeightData,
	output wire logic                                   arrayWeightBank,
	output wire logic                                   arrayInValid,
	output wire logic                                   arrayInBank,
	output wire logic                                   arrayInUnsigned,
	output wire logic        [(dataWidth-1):0]          arrayInData[0:(rows-1)],
	input       logic                                   arrayOutValid,//Only while this core owns the array
	input       logic signed [(psumWidth-1):0]          arrayOutData[0:(tile-1)]);
	//##################################################
	localparam int tileIdxW   =(numTile>1)   ?$clog2(numTile)   :1;
	localparam int channelW   =(inChannels>1)?$clog2(inChannels):1;
	localparam int pixels     =convHeight*convWidth;//Conv output pixels per pass
	localparam int pixelW     =(pixels>1)    ?$clog2(pixels)    :1;
	localparam int poolRowW   =(outHeight>1) ?$clog2(outHeight) :1;
	localparam int poolColW   =(outWidth>1)  ?$clog2(outWidth)  :1;
	//Psum buffer lane width: enough for the shifted bias plus inChannels column sums (not the full accWidth).
	localparam int sumBits    =psumWidth-1+((inChannels>1)?$clog2(inChannels):0);
	localparam int biasBits   =bWidth+biasShift-1;
	localparam int psumBufW   =((((sumBits>biasBits)?sumBits:biasBits)+2)<accWidth)?(((sumBits>biasBits)?sumBits:biasBits)+2):accWidth;
	localparam int psumWordW  =tile*psumBufW;//One psum-buffer word: all tile lanes of one pixel

	typedef enum logic[3:0]
		{IDLE,BIAS_REQ,BIAS_WAIT0,BIAS_WAIT1,BIAS_LOAD,WEIGHT_LOAD,STREAM_START,STREAM,WAIT_POOL} state_t;
	state_t state;

	//########################################
	//##         Progress  Counters         ##
	//########################################
	logic        [(tileIdxW-1):0]    tileIndex;//Current output-channel tile
	logic        [(channelW-1):0]    inputChannel;//Input channel of the current pass
	logic        [(wAddrW-1)  :0]    wbaseAddr;//Base address of the current tile's weights
	logic        [(wAddrW-1)  :0]    wpassAddr;//wbaseAddr + inputChannel*rows: first kernel term of this pass
	wire                             firstPass =(inputChannel==0);//Accumulate onto the bias
	wire                             lastPass  =(int'(inputChannel)==inChannels-1);//Send results to requant/pool

	//########################################
	//##          Weight  Loading           ##
	//########################################
	logic        [(rowIdxW-1):0]     issueRow;//Weight row whose request is being sent this cycle
	logic                            issueDone;//All rows requested for this pass
	logic        [1:0]               weightValid;//2-stage shift register tracking the 2-cycle read latency
	logic        [(rowIdxW-1):0]     weightRowPIP[0:1];//Row index travelling with the request
	wire                             weightLoad =weightValid[1] && (state==WEIGHT_LOAD);
	wire                             weightLast =weightLoad && (int'(weightRowPIP[1])==rows-1);

	//########################################
	//##     Window generator and array     ##
	//########################################
	logic                            windowStart;//One-clock pulse that starts streaming the pass
	wire                             windowBusy, windowDone;
	wire                             windowValid;
	wire         [(dataWidth-1):0]   windowData[0:(rows-1)];
	wire                             arrayValid;//A pixel's column sums leave the array
	wire signed  [(psumWidth-1):0]   arrayData[0:(tile-1)];

	//########################################
	//##       Psum accumulation path       ##
	//########################################
	//Stage A : array output; psum buffer read is issued for the same pixel
	//Stage B : wait (2-clock psum buffer read)
	//Stage C : sum =(bias or psum) + column sum; write back, or forward on the last pass
	logic        [(pixelW-1):0]      pixelCount;//Pixel index of the array output at stage A
	logic        [1:0]               accValid;//Stage B/C valid
	logic        [(pixelW-1):0]      accPixel[0:1];
	logic signed [(psumWidth-1):0]   accData[0:1][0:(tile-1)];
	logic                            passFinished;//Last pixel of the pass has been accumulated

	logic signed [(accWidth-1):0]    biasValue[0:(tile-1)];//Per-lane bias, sign-extended and shifted by biasShift
	logic signed [(accWidth-1):0]    previousSum[0:(tile-1)];//Psum buffer read data (valid at stage C)
	logic signed [(accWidth-1):0]    newSum[0:(tile-1)];//Stage C result
	wire         [(psumWordW-1):0]   psumReadWord;
	logic        [(psumWordW-1):0]   psumWriteWord;
	wire                             psumReadEnable  =arrayValid && !firstPass && !rst;
	wire                             psumWriteEnable =accValid[1] && !lastPass && !rst;

	//########################################
	//##       Requant -> Mask -> Pool      ##
	//########################################
	logic        [(outChannels-1):0] channelMaskLatched;//A 0 bit forces that channel's output to zero
	logic                            finalValid;//sumRegister holds a finished conv pixel
	logic signed [(accWidth-1):0]    sumRegister[0:(tile-1)];//Registered final sum (bias + all passes)
	wire         [(actWidth-1):0]    quantizedData[0:(tile-1)];
	logic                            convValid;//One-cycle pulse per conv pixel, feeds maxPool.inValid
	logic        [(actWidth-1):0]    convData[0:(tile-1)];
	wire                             poolValid, poolDone;
	wire         [(actWidth-1):0]    poolData[0:(tile-1)];
	logic        [(poolRowW-1):0]    poolRow;
	logic        [(poolColW-1):0]    poolCol;
	logic                            poolFinished;//Sticky poolDone for the current tile

	//##################################################
	function automatic logic signed[(accWidth-1):0] extendBias(input logic[(bWidth-1):0] value);
		extendBias ={{(accWidth-bWidth){value[bWidth-1]}}, value};
	endfunction

	function automatic logic signed[(accWidth-1):0] extendPsum(input logic signed[(psumWidth-1):0] value);
		extendPsum ={{(accWidth-psumWidth){value[psumWidth-1]}}, value};
	endfunction

	function automatic logic signed[(accWidth-1):0] extendBuffer(input logic signed[(psumBufW-1):0] value);
		extendBuffer =accWidth'(value);//Sign-extends: value is signed
	endfunction

	//##################################################
	convWindow#(
		.inChannels(inChannels), .inHeight(inHeight), .inWidth(inWidth),
		.inputLanes(inputLanes), .dataWidth(dataWidth),
		.kernelH(kernelH), .kernelW(kernelW))
		windowGen(
		.clk(clk), .rst(rst), .start(windowStart), .channel(inputChannel),
		.busy(windowBusy), .done(windowDone),
		.readEnable(readEnable), .readAddress(readAddress), .readValid(readValid), .readData(readData),
		.outValid(windowValid), .outWindow(windowData));

	//Shared array connection
	assign arrayWeightLoad =weightLoad;
	assign arrayWeightRow  =weightRowPIP[1];
	assign arrayWeightData =wdata;
	assign arrayWeightBank =1'b0;
	assign arrayInValid    =windowValid;
	assign arrayInBank     =1'b0;
	assign arrayInUnsigned =!inSigned;//conv1 signed, conv2 unsigned
	for(genvar r=0; r<rows; r=r+1)begin:ARRAY_INPUT
		assign arrayInData[r] =windowData[r];
	end
	assign arrayValid =arrayOutValid;
	for(genvar c=0; c<tile; c=c+1)begin:ARRAY_OUTPUT
		assign arrayData[c] =arrayOutData[c];
	end

	requantUsign#(
		.number(tile),
		.inWidth(accWidth), .outWidth(actWidth),
		.shift(requantShift))
		uRequant(
		.inData(sumRegister), .outData(quantizedData));

	maxPool#(
		.channels(tile), .inHeight(convHeight), .inWidth(convWidth),
		.dataWidth(actWidth), .kernelSize(poolKernelSize), .stride(poolStride))
		pool(
		.clk(clk), .rst(rst), .start(state==BIAS_REQ),
		.inValid(convValid), .inData(convData),
		.outValid(poolValid), .outData(poolData), .done(poolDone));

	//Psum buffer: one word per conv pixel, 2-clock read. Not needed when there is a single pass.
	if(inChannels>1)begin:PSUM_BUFFER
		localparam int psumAddrW =pixelW;
		xpm_memory_sdpram#(
			.ADDR_WIDTH_A(psumAddrW), .ADDR_WIDTH_B(psumAddrW),
			.BYTE_WRITE_WIDTH_A(psumWordW), .CLOCKING_MODE("common_clock"), .ECC_MODE("no_ecc"),
			.MEMORY_INIT_FILE("none"), .MEMORY_INIT_PARAM("0"), .MEMORY_PRIMITIVE("block"),
			.MEMORY_SIZE(psumWordW*pixels), .READ_DATA_WIDTH_B(psumWordW), .READ_LATENCY_B(2),
			.READ_RESET_VALUE_B("0"), .RST_MODE_B("SYNC"), .USE_MEM_INIT(0),
			.WRITE_DATA_WIDTH_A(psumWordW), .WRITE_MODE_B("read_first"))
			psumMemory(
			.clka(clk), .clkb(clk),
			.ena(psumWriteEnable), .wea(psumWriteEnable), .addra(accPixel[1]), .dina(psumWriteWord),
			.enb(psumReadEnable), .addrb(pixelCount), .doutb(psumReadWord),
			.rstb(rst), .regceb(1'b1), .sleep(1'b0),
			.injectsbiterra(1'b0), .injectdbiterra(1'b0), .sbiterrb(), .dbiterrb());
	end
	else begin:NO_PSUM_BUFFER
		assign psumReadWord ='0;
	end

	//##################################################
	always_comb begin
		waddr =wpassAddr+wAddrW'(issueRow);
		for(int lane=0; lane<tile; lane++)begin
			previousSum[lane] =extendBuffer($signed(psumReadWord[lane*psumBufW+:psumBufW]));
			if(firstPass) newSum[lane] =biasValue[lane]  +extendPsum(accData[1][lane]);
			else          newSum[lane] =previousSum[lane]+extendPsum(accData[1][lane]);
			psumWriteWord[lane*psumBufW+:psumBufW] =newSum[lane][(psumBufW-1):0];
		end
	end

	//Tile-major words; the receiver commits writes on the rising clock edge.
	assign outWriteEnable  =poolValid && busy && !rst;
	assign outWriteAddress =outAddrW'((int'(tileIndex)*outHeight+int'(poolRow))*outWidth+int'(poolCol));
	for(genvar l=0; l<tile; l=l+1)begin:OUTPUT_LANES
		assign outData[l] =poolData[l];
	end

	//##################################################
	//Accumulation and output datapath: runs whenever the array produces a pixel.
	always_ff@(posedge clk)begin
		if(rst)begin
			pixelCount <='0;
			accValid <='0;
			{accPixel[0],accPixel[1]} <='0;
			passFinished <=1'b0;
			{finalValid,convValid} <='0;
			for(int lane=0; lane<tile; lane++)
				{accData[0][lane],accData[1][lane],sumRegister[lane],convData[lane]} <='0;
		end
		else begin
			//Stage A -> B
			accValid[0] <=arrayValid;
			accPixel[0] <=pixelCount;
			for(int lane=0; lane<tile; lane++) accData[0][lane] <=arrayData[lane];
			if(state==WEIGHT_LOAD) pixelCount <='0;//Resynchronise at every pass (the array is empty here)
			else if(arrayValid)begin
				if(int'(pixelCount)==pixels-1) pixelCount <='0;
				else                           pixelCount <=pixelCount+1'b1;
			end
			//Stage B -> C
			accValid[1] <=accValid[0];
			accPixel[1] <=accPixel[0];
			for(int lane=0; lane<tile; lane++) accData[1][lane] <=accData[0][lane];
			//Stage C: the psum write happens through psumWriteEnable; the last pass goes to requant.
			finalValid <=accValid[1] && lastPass;
			if(accValid[1] && lastPass) for(int lane=0; lane<tile; lane++) sumRegister[lane] <=newSum[lane];
			if(state==WEIGHT_LOAD)                                  passFinished <=1'b0;
			else if(accValid[1] && int'(accPixel[1])==pixels-1)     passFinished <=1'b1;
			//Requant -> mask -> maxPool
			convValid <=finalValid;
			if(finalValid)begin
				for(int lane=0; lane<tile; lane++)begin
					if(channelMaskLatched[int'(tileIndex)*tile+lane]) convData[lane] <=quantizedData[lane];
					else                                             convData[lane] <='0;
				end
			end
		end
	end

	//Pass/tile controller
	always_ff@(posedge clk)begin
		if(rst)begin
			state <=IDLE;
			{busy,done} <=2'b0;
			{baddr,tileIndex,inputChannel} <='0;
			{wbaseAddr,wpassAddr} <='0;
			{issueRow,issueDone,weightValid} <='0;
			{weightRowPIP[0],weightRowPIP[1]} <='0;
			windowStart <=1'b0;
			channelMaskLatched <='1;
			{poolRow,poolCol} <='0;
			poolFinished <=1'b0;
			for(int lane=0; lane<tile; lane++) biasValue[lane] <='0;
		end
		else begin
			{done,windowStart} <=2'b00;

			if(poolValid&&busy)begin //pooling output address
				if(poolCol==(outWidth-1))begin
					poolCol <='0;
					if(poolRow==(outHeight-1)) poolRow <='0;
					else                       poolRow <=poolRow+1'b1;
				end
				else poolCol <=poolCol+1'b1;
			end
			if(poolDone) poolFinished <=1'b1;

			unique case(state)
				IDLE:begin
					busy <=1'b0;
					if(start)begin
						busy <=1'b1;
						channelMaskLatched <=channelMask;
						tileIndex <='0;
						{wbaseAddr,baddr} <='0;
						state <=BIAS_REQ;
					end
				end

				BIAS_REQ:begin
					baddr <=tileIndex;
					{poolRow,poolCol} <='0;
					poolFinished <=1'b0;
					inputChannel <='0;
					wpassAddr <=wbaseAddr;
					state <=BIAS_WAIT0;
				end

				BIAS_WAIT0: state <=BIAS_WAIT1;
				BIAS_WAIT1: state <=BIAS_LOAD;

				BIAS_LOAD:begin
					for(int lane=0; lane<tile; lane++) biasValue[lane] <=extendBias(bdata[lane])<<<biasShift;
					{issueRow,issueDone,weightValid} <='0;
					state <=WEIGHT_LOAD;
				end

				WEIGHT_LOAD:begin//Request rows 0..rows-1, capture each one 2 clocks later
					weightValid     <={weightValid[0],(!issueDone)};
					weightRowPIP[0] <=issueRow;
					weightRowPIP[1] <=weightRowPIP[0];
					if(!issueDone)begin
						if(int'(issueRow)==rows-1) issueDone <=1'b1;
						else                       issueRow  <=issueRow+1'b1;
					end
					if(weightLast) state <=STREAM_START;
				end

				STREAM_START:begin
					windowStart <=1'b1;
					state <=STREAM;
				end

				STREAM:if(passFinished && !windowBusy && !windowStart)begin
					if(!lastPass)begin
						inputChannel <=inputChannel+1'b1;
						wpassAddr    <=wpassAddr+wAddrW'(rows);
						{issueRow,issueDone,weightValid} <='0;
						state <=WEIGHT_LOAD;
					end
					else state <=WAIT_POOL;
				end

				WAIT_POOL:if(poolFinished || poolDone)begin
					//The last pooled write (if present) commits on this same edge.
					if(tileIndex !=(numTile-1))begin
						tileIndex <=tileIndex+1'b1;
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
		if(!rst && weightLoad && windowBusy)
			$fatal(1,"convLayer loaded weights while a pass was still streaming");
		if(!rst && arrayValid && state==WEIGHT_LOAD)
			$fatal(1,"convLayer array produced a pixel during weight loading");
		if(!rst && state==STREAM && passFinished && !windowBusy && !windowStart && pixelCount!='0)
			$fatal(1,"convLayer pass ended with %0d of %0d pixels", pixelCount, pixels);
		if(!rst && start && state!=IDLE)
			$warning("convLayer start ignored: core is busy");
		if(!rst && psumWriteEnable)
			for(int lane=0; lane<tile; lane++)
				if(newSum[lane]!==extendBuffer(newSum[lane][(psumBufW-1):0]))
					$fatal(1,"convLayer psum lane %0d does not fit in %0d bits", lane, psumBufW);
	end
	initial begin
		if(dataWidth!=8 || wWidth!=8)
			$fatal(1,"convLayer on cialEEngine needs 8-bit data and weights");
		if(tile<1 || outChannels<1 || outChannels%tile!=0)
			$fatal(1,"convLayer requires complete output tiles");
		if(strideH!=1 || strideW!=1 || padH!=(kernelH-1)/2 || padW!=(kernelW-1)/2 || kernelH%2==0 || kernelW%2==0)
			$fatal(1,"convLayer supports only stride 1 with same padding and odd kernels");
		if(inChannels<1 || inHeight<kernelH || inWidth<kernelW || inputLanes<1 ||
			poolKernelSize<1 || poolStride<1 || convHeight<poolKernelSize || convWidth<poolKernelSize)
			$fatal(1,"Invalid convLayer dimensions");
		if(accWidth<psumWidth+$clog2(inChannels)+1 || accWidth<dataWidth+wWidth+$clog2(totalKSize)+1 ||
			bWidth+biasShift>accWidth)
			$fatal(1,"Invalid convLayer arithmetic widths");
	end
	`endif
endmodule
