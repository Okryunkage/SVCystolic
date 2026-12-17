`timescale 1ns/1ps

//CNN accelerator (systolic version of mnistBRAMTOP in designs/cnn_mnist).
//conv1, conv2 and FC all run on ONE shared 9x9 cialEEngine (engine below: proposed PE + modified DiP path):
//  conv1: convInputReader+convCore -> convLayer
//  conv2: convInputReader+convCore -> convLayer
//  FC   : fcCore                   -> fcLayer (fcInputReader is unchanged)
//The layers run one after another, so the array is connected to whichever layer is busy.
//Everything else is identical to the original.
module cnnAccel#(
	parameter int tile =8,
	parameter int fcTile =5,
	parameter int dropProb1 =2,//Conv1 channel drop probability = dropProb1/16
	parameter int dropProb2 =3,//Conv2 channel drop probability = dropProb2/16
	parameter parameterDir ="data/mcdc_int8_fixed")(
	input logic clk,rst,start,mcMode,
	input logic modelSel,//MC mask SNG: 0 = LUT, 1 = MUX
	input logic imgWriteEnable,
	input logic[9:0] imgWriteAddress,
	input logic[7:0] imgWriteData,
	output wire logic imgReady,imgLoaded,imgLoadError,
	output wire logic busy,
	output logic done,resultValid,
	output logic[3:0] prediction,
	output wire logic signed[31:0] scores[0:9],
	output wire logic[7:0] usedMask1,
	output wire logic[15:0] usedMask2);

	//##################################################
	//Layer shapes: conv1 28x28x1 -> 8ch -> pool 14x14, conv2 14x14x8 -> 16ch -> pool 7x7, FC 784 -> 10
	localparam int wordWidth   =tile*8;//One feature-map word holds tile channels of 8-bit activations
	//Conv1
	localparam int c1Terms     =1*3*3;
	localparam int c1TermW     =$clog2(c1Terms);
	localparam int c1RowW      =$clog2(28), c1ColW =$clog2(28);
	localparam int c1WAddrW    =$clog2((8/tile)*c1Terms);
	localparam int c1BAddrW    =((8/tile)>1)?$clog2(8/tile):1;
	localparam int c1OutDepth  =(8/tile)*14*14;
	localparam int c1OutAddrW  =$clog2(c1OutDepth);
	//Conv2
	localparam int c2Terms     =8*3*3;
	localparam int c2TermW     =$clog2(c2Terms);
	localparam int c2RowW      =$clog2(14), c2ColW =$clog2(14);
	localparam int c2WAddrW    =$clog2((16/tile)*c2Terms);
	localparam int c2BAddrW    =((16/tile)>1)?$clog2(16/tile):1;
	localparam int c2OutDepth  =(16/tile)*7*7;
	localparam int c2OutAddrW  =$clog2(c2OutDepth);

	typedef enum logic[3:0] {IDLE,MASK_START,MASK_WAIT,START1,WAIT1,START2,WAIT2,
		START_FC,WAIT_FC,WAIT_ARGMAX} stateType;
	stateType state;
	logic savedMC;
	wire maskBusy,maskDone;
	wire[7:0] generatedMask1;
	wire[15:0] generatedMask2;
	wire imageReadEnable,imageReadValid;
	wire[9:0] imageReadAddress;
	wire[7:0] imageReadData[0:0];
	wire linkReadEnable,linkReadValid,fcReadEnable,fcReadValid;
	wire[c1OutAddrW-1:0] linkReadAddress;
	wire[c2OutAddrW-1:0] fcReadAddress;
	wire[7:0] linkReadData[0:tile-1],fcReadData[0:tile-1];
	wire fcRequestEnable,fcInputValid;
	wire[9:0] fcRequestIndex;
	wire[7:0] fcInput;
	wire busy1,busy2,busyFC,done1,done2,doneFC;
	wire[10:0] fcWaddr;
	wire fcBaddr;
	wire signed[fcTile-1:0][7:0] fcWdata;//Packed, as produced by paramMEM
	wire signed[fcTile-1:0][7:0] fcBdata;
	wire signed[7:0] fcWlane[0:fcTile-1];//Unpacked, as expected by fcCore
	wire signed[7:0] fcBlane[0:fcTile-1];
	wire[3:0] maximumIndex;
	wire maximumValid;
	wire acceptedStart =(state==IDLE) && start && imgLoaded && !imgWriteEnable && !rst;

	//Shared systolic array: 9 rows (3x3 kernel taps / 9 FC inputs) x 8 columns (output channels)
	//Shared cialEEngine: 9x9 (rows = 3x3 kernel taps / 9 FC inputs, columns = output channels)
	localparam int saN         =9;
	localparam int saPsumWidth =8+8+1+$clog2(saN)+1;
	localparam int saRowW      =$clog2(saN);
	logic                              saWeightLoad, saWeightBank, saInValid, saInBank, saInUnsigned;
	logic[saRowW-1:0]                  saWeightRow;
	logic signed[saN-1:0][7:0]         saWeightData;
	logic[7:0]                         saInData[0:saN-1];
	wire                               saOutValid;
	wire signed[saPsumWidth-1:0]       saOutData[0:saN-1];
	wire signed[saPsumWidth-1:0]       saOutConv[0:tile-1];//Columns 0..7 for the conv layers
	//Per-layer requests to the shared engine
	wire                               saWeightLoad1, saWeightLoad2, saWeightLoadFC;
	wire                               saWeightBank1, saWeightBank2, saWeightBankFC;
	wire[saRowW-1:0]                   saWeightRow1, saWeightRow2, saWeightRowFC;
	wire signed[tile-1:0][7:0]         saWeightData1, saWeightData2;//conv: 8 columns
	wire signed[saN-1:0][7:0]          saWeightDataFC;
	wire                               saInValid1, saInValid2, saInValidFC;
	wire                               saInBank1, saInBank2, saInBankFC;
	wire                               saInUnsigned1, saInUnsigned2, saInUnsignedFC;
	wire[7:0]                          saInData1[0:saN-1], saInData2[0:saN-1], saInDataFC[0:saN-1];
	for(genvar c=0; c<tile; c=c+1)begin:CONV_COLUMNS
		assign saOutConv[c] =saOutData[c];
	end

	//Conv1 internal signals
	wire[c1WAddrW-1:0] waddr1;
	wire[c1BAddrW-1:0] baddr1;
	wire signed[tile-1:0][7:0] wdata1,bdata1;
	wire outWriteEnable1;
	wire[c1OutAddrW-1:0] outWriteAddress1;
	wire[7:0] outData1[0:tile-1];
	wire[wordWidth-1:0] writeWord1,readWord1;
	logic[1:0] readValidPipeline1;

	//Conv2 internal signals
	wire[c2WAddrW-1:0] waddr2;
	wire[c2BAddrW-1:0] baddr2;
	wire signed[tile-1:0][7:0] wdata2,bdata2;
	wire outWriteEnable2;
	wire[c2OutAddrW-1:0] outWriteAddress2;
	wire[7:0] outData2[0:tile-1];
	wire[wordWidth-1:0] writeWord2,readWord2;
	logic[1:0] readValidPipeline2;

	assign busy =(state!=IDLE);
	assign imgReady =!busy && !start && !rst;
	assign usedMask1 =savedMC?generatedMask1:8'hff;
	assign usedMask2 =savedMC?generatedMask2:16'hffff;

	//##################################################
	//Feature-map memory ports: the core writes while busy; the next layer reads after it is done.
	wire writeRequest1 =outWriteEnable1 && !rst;
	wire readRequest1  =linkReadEnable && !rst && !busy1 && !writeRequest1 && linkReadAddress<c1OutDepth;
	wire[c1OutAddrW-1:0] memoryAddress1 =writeRequest1?outWriteAddress1:linkReadAddress;
	assign linkReadValid =readValidPipeline1[1] && !rst;

	wire writeRequest2 =outWriteEnable2 && !rst;
	wire readRequest2  =fcReadEnable && !rst && !busy2 && !writeRequest2 && fcReadAddress<c2OutDepth;
	wire[c2OutAddrW-1:0] memoryAddress2 =writeRequest2?outWriteAddress2:fcReadAddress;
	assign fcReadValid =readValidPipeline2[1] && !rst;

	for(genvar lane =0;lane<tile;lane =lane+1)begin:MEMORY_LANES
		assign writeWord1[lane*8+:8] =outData1[lane];
		assign linkReadData[lane]    =readWord1[lane*8+:8];
		assign writeWord2[lane*8+:8] =outData2[lane];
		assign fcReadData[lane]      =readWord2[lane*8+:8];
	end

	//paramMEM words are packed; fcCore takes one weight/bias per lane.
	for(genvar l =0;l<fcTile;l =l+1)begin:FC_LANES
		assign fcWlane[l] =fcWdata[l];
		assign fcBlane[l] =fcBdata[l];
	end

	//##################################################
	mnistImageMEM imageMemory(
		.clk(clk),.rst(rst),.writeEnable(imgWriteEnable && imgReady),
		.writeAddress(imgWriteAddress),.writeData(imgWriteData),
		.loaded(imgLoaded),.loadError(imgLoadError),
		.readEnable(imageReadEnable),.readAddress(imageReadAddress),
		.readValid(imageReadValid),.readData(imageReadData));

	//RO-based RNG and LUT/MUX SNGs are inside the mask generator.
	dropChannelMask#(.channels1(8),.channels2(16),.dropProb1(dropProb1),.dropProb2(dropProb2)) maskGenerator(
		.clk(clk),.rst(rst),.start(state==MASK_START),.modelSel(modelSel),
		.busy(maskBusy),.done(maskDone),.mask1(generatedMask1),.mask2(generatedMask2));

	//##################################################
	//Conv1: image (28x28x1) -> featureMemory1 (14x14x8)
	paramMEM#(.tile(tile),.inChannels(1),.outChannels(8),.kernelH(3),.kernelW(3),.wWidth(8),.bWidth(8),
		.wInitFile({parameterDir,"/conv1_w.mem"}),.bInitFile({parameterDir,"/conv1_b.mem"})) conv1Memory(
		.clk(clk),.waddr(waddr1),.baddr(baddr1),.wdata(wdata1),.bdata(bdata1));
	//9x8 systolic array; reads the image memory directly in raster order (no convInputReader).
	convLayer#(.tile(tile),.inChannels(1),.outChannels(8),.inHeight(28),.inWidth(28),
		.kernelH(3),.kernelW(3),.inputLanes(1),
		.dataWidth(8),.wWidth(8),.bWidth(8),.accWidth(32),.actWidth(8),
		.biasShift(5),.requantShift(7),.inSigned(1'b1),
		.poolKernelSize(2),.poolStride(2)) conv1(
		.clk(clk),.rst(rst),.start(state==START1),.channelMask(usedMask1),
		.readEnable(imageReadEnable),.readAddress(imageReadAddress),
		.readValid(imageReadValid),.readData(imageReadData),
		.wdata(wdata1),.bdata(bdata1),.waddr(waddr1),.baddr(baddr1),
		.busy(busy1),.done(done1),.outWriteEnable(outWriteEnable1),.outWriteAddress(outWriteAddress1),.outData(outData1),
		.arrayWeightLoad(saWeightLoad1),.arrayWeightRow(saWeightRow1),.arrayWeightData(saWeightData1),.arrayWeightBank(saWeightBank1),
		.arrayInValid(saInValid1),.arrayInBank(saInBank1),.arrayInUnsigned(saInUnsigned1),.arrayInData(saInData1),
		.arrayOutValid(saOutValid && busy1),.arrayOutData(saOutConv));
	xpm_memory_spram#(
		.ADDR_WIDTH_A(c1OutAddrW),.BYTE_WRITE_WIDTH_A(wordWidth),.ECC_MODE("no_ecc"),
		.MEMORY_INIT_FILE("none"),.MEMORY_INIT_PARAM("0"),.MEMORY_PRIMITIVE("block"),
		.MEMORY_SIZE(wordWidth*c1OutDepth),.READ_DATA_WIDTH_A(wordWidth),.READ_LATENCY_A(2),
		.READ_RESET_VALUE_A("0"),.RST_MODE_A("SYNC"),.USE_MEM_INIT(0),
		.WRITE_DATA_WIDTH_A(wordWidth),.WRITE_MODE_A("read_first")) featureMemory1(
		.clka(clk),.ena(writeRequest1 || readRequest1),.wea(writeRequest1),
		.addra(memoryAddress1),.dina(writeWord1),.douta(readWord1),.regcea(1'b1),.rsta(rst),
		.sleep(1'b0),.injectsbiterra(1'b0),.injectdbiterra(1'b0),.sbiterra(),.dbiterra());

	//##################################################
	//Conv2: featureMemory1 (14x14x8) -> featureMemory2 (7x7x16)
	paramMEM#(.tile(tile),.inChannels(8),.outChannels(16),.kernelH(3),.kernelW(3),.wWidth(8),.bWidth(8),
		.wInitFile({parameterDir,"/conv2_w.mem"}),.bInitFile({parameterDir,"/conv2_b.mem"})) conv2Memory(
		.clk(clk),.waddr(waddr2),.baddr(baddr2),.wdata(wdata2),.bdata(bdata2));
	//Same 9x8 array; one pass per input channel (8 passes per output tile).
	convLayer#(.tile(tile),.inChannels(8),.outChannels(16),.inHeight(14),.inWidth(14),
		.kernelH(3),.kernelW(3),.inputLanes(tile),
		.dataWidth(8),.wWidth(8),.bWidth(8),.accWidth(32),.actWidth(8),
		.biasShift(5),.requantShift(8),.inSigned(1'b0),
		.poolKernelSize(2),.poolStride(2)) conv2(
		.clk(clk),.rst(rst),.start(state==START2),.channelMask(usedMask2),
		.readEnable(linkReadEnable),.readAddress(linkReadAddress),
		.readValid(linkReadValid),.readData(linkReadData),
		.wdata(wdata2),.bdata(bdata2),.waddr(waddr2),.baddr(baddr2),
		.busy(busy2),.done(done2),.outWriteEnable(outWriteEnable2),.outWriteAddress(outWriteAddress2),.outData(outData2),
		.arrayWeightLoad(saWeightLoad2),.arrayWeightRow(saWeightRow2),.arrayWeightData(saWeightData2),.arrayWeightBank(saWeightBank2),
		.arrayInValid(saInValid2),.arrayInBank(saInBank2),.arrayInUnsigned(saInUnsigned2),.arrayInData(saInData2),
		.arrayOutValid(saOutValid && busy2),.arrayOutData(saOutConv));
	xpm_memory_spram#(
		.ADDR_WIDTH_A(c2OutAddrW),.BYTE_WRITE_WIDTH_A(wordWidth),.ECC_MODE("no_ecc"),
		.MEMORY_INIT_FILE("none"),.MEMORY_INIT_PARAM("0"),.MEMORY_PRIMITIVE("block"),
		.MEMORY_SIZE(wordWidth*c2OutDepth),.READ_DATA_WIDTH_A(wordWidth),.READ_LATENCY_A(2),
		.READ_RESET_VALUE_A("0"),.RST_MODE_A("SYNC"),.USE_MEM_INIT(0),
		.WRITE_DATA_WIDTH_A(wordWidth),.WRITE_MODE_A("read_first")) featureMemory2(
		.clka(clk),.ena(writeRequest2 || readRequest2),.wea(writeRequest2),
		.addra(memoryAddress2),.dina(writeWord2),.douta(readWord2),.regcea(1'b1),.rsta(rst),
		.sleep(1'b0),.injectsbiterra(1'b0),.injectdbiterra(1'b0),.sbiterra(),.dbiterra());

	//##################################################
	//FC: featureMemory2 (784 logical inputs, channel-major) -> scores[0:9]
	fcInputReader#(.inChannels(16),.inHeight(7),.inWidth(7),.inputLanes(tile)) fcReader(
		.clk(clk),.rst(rst),.requestEn(fcRequestEnable),.requestIndex(fcRequestIndex),
		.readEnable(fcReadEnable),.readAddress(fcReadAddress),.readValid(fcReadValid),.readData(fcReadData),
		.outValid(fcInputValid),.outData(fcInput));
	paramMEM#(
		.tile(fcTile),.inChannels(784),.outChannels(10),.kernelH(1),.kernelW(1),
		.wWidth(8),.bWidth(8),
		.wInitFile({parameterDir,"/classifier_w.mem"}),.bInitFile({parameterDir,"/classifier_b.mem"})) fcMemory(
		.clk(clk),.waddr(fcWaddr),.baddr(fcBaddr),.wdata(fcWdata),.bdata(fcBdata));
	//FC on the shared array: 9 inputs per array pixel, fcTile(5) of the 8 columns used.
	fcLayer#(.tile(fcTile),.inNum(784),
		.dataWidth(8),.bWidth(8),.accWidth(32),.biasShift(4),
		.rows(saN),.arrayCols(saN)) classifier(
		.clk(clk),.rst(rst),.start(state==START_FC),
		.requestEnable(fcRequestEnable),.requestIndex(fcRequestIndex),.inValid(fcInputValid),.inData(fcInput),
		.wdata(fcWlane),.bdata(fcBlane),.waddr(fcWaddr),.baddr(fcBaddr),
		.busy(busyFC),.done(doneFC),.outData(scores),
		.arrayWeightLoad(saWeightLoadFC),.arrayWeightRow(saWeightRowFC),.arrayWeightData(saWeightDataFC),.arrayWeightBank(saWeightBankFC),
		.arrayInValid(saInValidFC),.arrayInBank(saInBankFC),.arrayInUnsigned(saInUnsignedFC),.arrayInData(saInDataFC),
		.arrayOutValid(saOutValid && busyFC),.arrayOutData(saOutData));

	//##################################################
	//Shared cialEEngine: connected to the layer that is running (only one is busy at a time).
	//The conv layers drive 8 weight columns; column 8 gets zero weights.
	always_comb begin
		saWeightLoad =1'b0;  saWeightBank =1'b0;  saWeightRow ='0;  saWeightData ='0;
		saInValid    =1'b0;  saInBank     =1'b0;  saInUnsigned =1'b0;
		for(int r=0; r<saN; r++) saInData[r] ='0;
		if(busy1)begin
			saWeightLoad =saWeightLoad1; saWeightBank =saWeightBank1; saWeightRow =saWeightRow1; saWeightData ={8'sd0,saWeightData1};
			saInValid    =saInValid1;    saInBank     =saInBank1;     saInUnsigned =saInUnsigned1; saInData =saInData1;
		end
		else if(busy2)begin
			saWeightLoad =saWeightLoad2; saWeightBank =saWeightBank2; saWeightRow =saWeightRow2; saWeightData ={8'sd0,saWeightData2};
			saInValid    =saInValid2;    saInBank     =saInBank2;     saInUnsigned =saInUnsigned2; saInData =saInData2;
		end
		else if(busyFC)begin
			saWeightLoad =saWeightLoadFC; saWeightBank =saWeightBankFC; saWeightRow =saWeightRowFC; saWeightData =saWeightDataFC;
			saInValid    =saInValidFC;    saInBank     =saInBankFC;     saInUnsigned =saInUnsignedFC; saInData =saInDataFC;
		end
	end

	cialEEngine#(.N(saN)) engine(
		.clk(clk),.rst(rst),
		.weightLoad(saWeightLoad),.weightRow(saWeightRow),.weightBank(saWeightBank),.weightData(saWeightData),
		.inValid(saInValid),.inBank(saInBank),.inUnsigned(saInUnsigned),.inData(saInData),
		.outValid(saOutValid),.outData(saOutData));
	argmaxPIP#(.width(32),.number(10)) classify(
		.clk(clk),.rst(rst),.inValid((state==WAIT_FC) && doneFC),
		.inData(scores),.outValid(maximumValid),.outIndex(maximumIndex));

	//##################################################
	always_ff@(posedge clk)begin
		if(rst)begin
			readValidPipeline1 <='0;
			readValidPipeline2 <='0;
		end
		else begin
			readValidPipeline1 <={readValidPipeline1[0],readRequest1};
			readValidPipeline2 <={readValidPipeline2[0],readRequest2};
		end
	end

	always_ff@(posedge clk)begin
		if(rst)begin
			state <=IDLE;
			savedMC <=0;
			done <=0;
			resultValid <=0;
			prediction <=0;
		end
		else begin
			done <=0;
			if(imgWriteEnable && imgReady) resultValid <=0;
			case(state)
				IDLE: if(acceptedStart)begin
					savedMC <=mcMode;
					resultValid <=0;
					state <=mcMode?MASK_START:START1;
				end
				MASK_START: state <=MASK_WAIT;
				MASK_WAIT: if(maskDone) state <=START1;
				START1: state <=WAIT1;
				WAIT1: if(done1) state <=START2;
				START2: state <=WAIT2;
				WAIT2: if(done2) state <=START_FC;
				START_FC: state <=WAIT_FC;
				WAIT_FC: if(doneFC) state <=WAIT_ARGMAX;
				WAIT_ARGMAX: if(maximumValid)begin
					prediction <=maximumIndex;
					resultValid <=1;
					done <=1;
					state <=IDLE;
				end
				default: state <=IDLE;
			endcase
		end
	end
	`ifndef SYNTHESIS
	initial if(tile!=8 || fcTile!=5) $fatal(1,"BRAM integration requires Conv tile=8 and FC tile=5");
	always@(posedge clk)begin
		if(!rst && linkReadEnable && !readRequest1) $fatal(1,"featureMemory1 read not accepted");
		if(!rst && fcReadEnable && !readRequest2) $fatal(1,"featureMemory2 read not accepted");
		if(!rst && writeRequest1 && outWriteAddress1>=c1OutDepth) $fatal(1,"featureMemory1 write out of range");
		if(!rst && writeRequest2 && outWriteAddress2>=c2OutDepth) $fatal(1,"featureMemory2 write out of range");
	end
	`endif
endmodule