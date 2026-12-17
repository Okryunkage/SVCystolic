`timescale 1ns/1ps

//Line-buffer window generator for stride-1 "same" convolution, 2-clock memory response.
//
//One pass streams one input channel of the feature map in raster order and emits one
//kernelH x kernelW window per conv output pixel, also in raster order (one window per clock).
//
//The stream walks (inHeight+padH) x (inWidth+padW) positions. Positions past the bottom or right
//edge are not read from memory; they push zeros, which become the bottom/right padding.
//At stream position (y,x) the newest column of the window is input column x, rows y-kernelH+1..y,
//so the finished window is centred on conv pixel (y-padH, x-padW).
//Top/left padding is applied at the output by zeroing taps whose input row/column is negative
//(those taps still hold the previous row's tail or the previous pass).
//
//Memory layout matches convInputReader: address =((channel/inputLanes)*inHeight +row)*inWidth +column,
//lane =channel%inputLanes. Within one channel group the in-range positions are consecutive
//addresses, so the read address is simply incremented.
module windowGenerator#(
	parameter int inChannels=8, inHeight=14, inWidth=14, inputLanes=8, dataWidth=8,         inL1=inputLanes-1, dW1=dataWidth-1,
	parameter int kernelH=3, kernelW=3,
	parameter int padH        =(kernelH-1)/2,
	parameter int padW        =(kernelW-1)/2,
	parameter int taps        =kernelH*kernelW,
	parameter int channelW    =(inChannels>1)?$clog2(inChannels):1,                               chW1=channelW-1,
	parameter int memoryDepth =((inChannels+inputLanes-1)/inputLanes)*inHeight*inWidth,
	parameter int addrW       =(memoryDepth>1)?$clog2(memoryDepth):1,                            addrW1=addrW-1)(
	//##################################################
	input       logic          clk, rst, start,
	input       logic [chW1:0] channel,//Input channel streamed in this pass, latched at start

	output      logic          busy,//High from start until the last window has been emitted
	output      logic          done,//One-clock pulse, one clock after the last window
	//Latency: a stream position read at stage 0 leaves outWindow 4 clocks later (2 memory + window + output register).

	output wire logic          readEnable,
	output      logic[addrW1:0] readAddress,
	input       logic          readValid,
	input       logic[dW1:0]   readData[0:inL1],

	output wire logic          outValid,
	output      logic[dW1:0]   outWindow[0:(taps-1)]);//Registered tap kernelRow*kernelW+kernelCol, zero where it falls in padding
	//##################################################
	localparam int streamH    =inHeight+padH;//Stream rows, including the bottom padding rows
	localparam int streamW    =inWidth +padW;//Stream columns, including the right padding columns
	localparam int rowW       =(streamH>1)?$clog2(streamH):1, rW1=rowW-1;
	localparam int colW       =(streamW>1)?$clog2(streamW):1, cW1=colW-1;
	localparam int laneW      =(inputLanes>1)?$clog2(inputLanes):1, lW1=laneW-1;
	localparam int historyRows=(kernelH>1)?kernelH-1:1;//Line buffers: previous kernelH-1 stream rows

	//########################################
	//##       Stage 0: stream counter      ##
	//########################################
	logic                running;//Stream positions are still being issued
	logic        [rW1:0] streamRow;
	logic        [cW1:0] streamCol;
	logic        [lW1:0] laneLatched;//channel%inputLanes for this pass
	wire                 inRange =(int'(streamRow)<inHeight) && (int'(streamCol)<inWidth);
	wire                 lastPosition =(int'(streamRow)==streamH-1) && (int'(streamCol)==streamW-1);

	assign readEnable =running && inRange && !rst;

	//########################################
	//##    Stage 1-2: memory read latency  ##
	//########################################
	logic        [1:0]   validPIP;//Stream position valid
	logic        [1:0]   rangePIP;//Position was read from memory (otherwise it is padding)
	logic        [rW1:0] rowPIP[0:1];
	logic        [cW1:0] colPIP[0:1];
	logic        [1:0]   lastPIP;

	//########################################
	//##  Stage 2: line buffers and window  ##
	//########################################
	logic        [dW1:0] lineBuffer[0:(historyRows-1)][0:(streamW-1)];//[d][x]: stream row y-1-d at column x
	logic        [dW1:0] incoming;//Value of the current stream position (0 for padding)
	logic        [dW1:0] columnVector[0:(kernelH-1)];//Rows y-kernelH+1..y of the current column, oldest first
	logic        [dW1:0] window[0:(kernelH-1)][0:(kernelW-1)];//[i][j]: kernel row i, kernel column j

	//########################################
	//##   Stage 3: window + its position   ##
	//########################################
	logic                windowValid;
	logic                windowLast;
	logic signed [rowW:0] centerRow;//Conv pixel the window is centred on (one extra bit for -padH)
	logic signed [colW:0] centerCol;
	logic        [(kernelH-1):0] tapRowInside;//Kernel row i lands inside the image
	logic        [(kernelW-1):0] tapColInside;//Kernel column j lands inside the image

	//########################################
	//##  Stage 4: masked, registered output ##
	//########################################
	//The padding mask is applied here, behind a register, so the comparators do not sit in
	//front of the row-0 multipliers of the systolic array (row 0 has no skew register).
	logic                outValidReg;
	logic                outLast;

	assign outValid =outValidReg && !rst;

	//##################################################
	always_comb begin
		incoming =rangePIP[1]?readData[laneLatched]:'0;
		columnVector[kernelH-1] =incoming;
		for(int i=0; i<kernelH-1; i++) columnVector[i] =lineBuffer[kernelH-2-i][colPIP[1]];
	end

	always_comb begin
		for(int i=0; i<kernelH; i++) tapRowInside[i] =(int'(centerRow)-padH+i>=0) && (int'(centerRow)-padH+i<inHeight);
		for(int j=0; j<kernelW; j++) tapColInside[j] =(int'(centerCol)-padW+j>=0) && (int'(centerCol)-padW+j<inWidth);
	end

	//Output register: no reset, validity is carried by outValidReg.
	always_ff@(posedge clk)begin
		for(int i=0; i<kernelH; i++)begin
			for(int j=0; j<kernelW; j++)begin
				if(tapRowInside[i] && tapColInside[j]) outWindow[i*kernelW+j] <=window[i][j];
				else                                   outWindow[i*kernelW+j] <='0;
			end
		end
	end

	//Line buffers and window hold no reset: stale entries are masked at the output.
	always_ff@(posedge clk)begin
		if(!rst && validPIP[1])begin
			if(kernelH>1)begin
				lineBuffer[0][colPIP[1]] <=incoming;
				for(int d=1; d<kernelH-1; d++) lineBuffer[d][colPIP[1]] <=lineBuffer[d-1][colPIP[1]];
			end
			for(int i=0; i<kernelH; i++)begin
				for(int j=0; j<kernelW-1; j++) window[i][j] <=window[i][j+1];
				window[i][kernelW-1] <=columnVector[i];
			end
		end
	end

	always_ff@(posedge clk)begin
		if(rst)begin
			{running,busy,done} <='0;
			{streamRow,streamCol,laneLatched,readAddress} <='0;
			{validPIP,rangePIP,lastPIP} <='0;
			{rowPIP[0],rowPIP[1],colPIP[0],colPIP[1]} <='0;
			{windowValid,windowLast,outValidReg,outLast} <='0;
			{centerRow,centerCol} <='0;
		end
		else begin
			done <=1'b0;

			//Stage 0
			if(start && !busy)begin
				running     <=1'b1;
				busy        <=1'b1;
				{streamRow,streamCol} <='0;
				laneLatched <=laneW'(int'(channel)%inputLanes);
				readAddress <=addrW'((int'(channel)/inputLanes)*inHeight*inWidth);
			end
			else if(running)begin
				if(inRange) readAddress <=readAddress+1'b1;
				if(lastPosition) running <=1'b0;
				if(int'(streamCol)==streamW-1)begin
					streamCol <='0;
					streamRow <=streamRow+1'b1;
				end
				else streamCol <=streamCol+1'b1;
			end

			//Stage 1-2
			validPIP  <={validPIP[0],running};
			rangePIP  <={rangePIP[0],(running && inRange)};
			lastPIP   <={lastPIP[0],(running && lastPosition)};
			rowPIP[0] <=streamRow;
			rowPIP[1] <=rowPIP[0];
			colPIP[0] <=streamCol;
			colPIP[1] <=colPIP[0];

			//Stage 3
			windowValid <=validPIP[1] && (int'(rowPIP[1])>=padH) && (int'(colPIP[1])>=padW);
			windowLast  <=lastPIP[1];
			if(validPIP[1])begin
				centerRow <=$signed({1'b0,rowPIP[1]})-(rowW+1)'(padH);
				centerCol <=$signed({1'b0,colPIP[1]})-(colW+1)'(padW);
			end

			//Stage 4
			outValidReg <=windowValid;
			outLast     <=windowLast;
			if(outLast)begin
				busy <=1'b0;
				done <=1'b1;
			end
		end
	end

	//##################################################
	`ifndef SYNTHESIS
	always@(posedge clk)begin
		if(!rst && rangePIP[1] && readValid!==1'b1)
			$fatal(1,"windowGenerator requires a two-clock memory response");
		if(!rst && start && !busy && int'(channel)>=inChannels)
			$fatal(1,"windowGenerator channel out of range");
	end
	initial begin
		if(kernelH<1 || kernelW<1 || kernelH%2==0 || kernelW%2==0)
			$fatal(1,"windowGenerator requires odd kernel sizes (same padding)");
		if(inputLanes<1 || dataWidth<1 || inChannels<1 || inHeight<kernelH || inWidth<kernelW)
			$fatal(1,"Invalid windowGenerator parameters");
	end
	`endif
endmodule
