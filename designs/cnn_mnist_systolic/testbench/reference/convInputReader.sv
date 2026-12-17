`timescale 1ns/1ps
//ConvInputReader based on 2-clock memory response

module convInputReader#(
	parameter int inChannels=1, inHeight=28, inWidth=28, inputLanes=1, dataWidth=8,                 inL1=inputLanes-1, dW1=dataWidth-1,
	//inputLanes: number of channel values read in parallel per memory address.
	//ex) if inputLanes=2, two channel values stored in one address.
	parameter int kernelH=3, kernelW=3, strideH=1, strideW=1, padH=1, padW=1,
	parameter int convHeight  =(inHeight+2*padH-kernelH)/strideH+1,
	parameter int convWidth   =(inWidth+2*padW-kernelW)/strideW+1,
	parameter int termIdxW    =(inChannels*kernelH*kernelW>1)?$clog2(inChannels*kernelH*kernelW):1, tiW1=termIdxW-1,
	parameter int rowW        =(convHeight>1)?$clog2(convHeight):1,                                 rW1=rowW-1,
	parameter int colW        =(convWidth>1)?$clog2(convWidth):1,                                   cW1=colW-1,
	parameter int memoryDepth =((inChannels+inputLanes-1)/inputLanes)*inHeight*inWidth,
	parameter int addrW       =(memoryDepth>1)?$clog2(memoryDepth):1, addrW1=addrW-1)(

	input  logic           clk, rst, requestEnable,
	input  logic [tiW1:0]  requestTerm,//Flattened kernel term index from convCore(issueTerm): channel*(kernelH*kernelW) +kernelRow*kernelW + kernelCol
	//Location of kernel in featuremap
	input  logic [rW1:0]   requestRow,
	input  logic [cW1:0]   requestColumn,

	output logic           readEnable,
	output logic[addrW1:0] readAddress,
	input  logic           readValid,
	input  logic[dW1:0]    readData[0:inL1],

	output wire logic        outValid,
	output      logic[dW1:0] outData);

	localparam int laneW      =(inputLanes>1)?$clog2(inputLanes):1, lW1=laneW-1;
	localparam int channelW   =(inChannels>1)?$clog2(inChannels):1;
	localparam int kernelRowW =(kernelH>1)   ?$clog2(kernelH):1;
	localparam int kernelColW =(kernelW>1)   ?$clog2(kernelW):1;
	localparam int decodeW    =channelW +kernelRowW +kernelColW, decW1=decodeW-1;

	localparam int totalKSize =inChannels*kernelH*kernelW;

	(*rom_style="distributed"*) logic[decW1:0] termLookup[0:(totalKSize-1)];
	//LUT-based ROM for requestTerm.
	wire[decW1:0] decodedTerm =termLookup[requestTerm];
	//only requestTerm part of LUT is used.
	initial begin
		for(int t=0;t<totalKSize;t++)
			termLookup[t] ={channelW'(t/(kernelH*kernelW)),
							//About which channel requestedTerm belongs to
							kernelRowW'((t/kernelW)%kernelH),
							//About which Row of kernel the requestedTerm belongs to
							kernelColW'(t%kernelW)};
							//About which Column of kernel the requestedTerm belongs to
	end

	int          inputChannel, inputRow, inputColumn;
	logic        requestPadding;
	logic[1:0]   validPIP, paddingPIP;
	logic[lW1:0] lanePIP[0:1];

	always_comb begin
		inputChannel   =int'(decodedTerm[decW1:(kernelRowW+kernelColW)]);
		inputRow       =int'(requestRow)*strideH    +int'(decodedTerm[kernelColW +:kernelRowW]) -padH;
		inputColumn    =int'(requestColumn)*strideW +int'(decodedTerm[0 +:kernelColW])          -padW;

		requestPadding =(inputRow<0)||(inputRow>=inHeight)||(inputColumn<0)||(inputColumn>=inWidth);
		readEnable     =(requestEnable)&&(!requestPadding)&&(!rst);

		if(readEnable)
			 readAddress =addrW'((inputChannel /inputLanes *inHeight +inputRow) *inWidth +inputColumn);
		else readAddress ='0;

		if(outValid && !paddingPIP[1]) outData =readData[lanePIP[1]];
		else                           outData ='0;
	end

	assign outValid =validPIP[1] && !rst;

	always_ff@(posedge clk)begin
		if(rst)begin
			{validPIP,paddingPIP} <='0;
			{lanePIP[0],lanePIP[1]} <='0;
		end
		else begin
			validPIP   <={validPIP[0],requestEnable};
			paddingPIP <={paddingPIP[0],requestPadding};
			lanePIP[0] <=laneW'(inputChannel%inputLanes);
			lanePIP[1] <=lanePIP[0];
		end
	end

	`ifndef SYNTHESIS
	always@(posedge clk)begin
		if(!rst && outValid && !paddingPIP[1] && readValid!==1'b1)
			$fatal(1,"convInputReader requires a two-clock memory response");
		if(!rst && requestEnable && int'(requestTerm)>=totalKSize)
			$fatal(1,"convInputReader term out of range");
	end
	initial if(inputLanes<1 || dataWidth<1 || inChannels<1 || inHeight<1 || inWidth<1)
		$fatal(1,"Invalid convInputReader parameters");
	`endif
endmodule