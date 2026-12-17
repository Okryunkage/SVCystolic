`timescale 1ns/1ps

//Bit-exact comparison: fcInputReader+fcCore (reference) vs fcInputReader+fcLayer on a 9x9 cialEEngine.
//Random feature map (16x7x7, 8 lanes per word), random weights and biases; outData must match.
module tb_fcLayer#(
	parameter int TILE=5, IN_NUM=784, OUT_NUM=10,
	parameter int B_SHIFT=4,
	parameter int W_RANGE=128,//Random weights are drawn from -W_RANGE..W_RANGE-1
	parameter int RUNS=3,
	parameter int SEED=1);
	//##################################################
	localparam int dataWidth  =8, wWidth=8, bWidth=8, accWidth=32;
	localparam int inChannels =16, inHeight=7, inWidth=7, lanes=8;
	localparam int numTile    =(OUT_NUM+TILE-1)/TILE;
	localparam int wDepth     =numTile*IN_NUM;
	localparam int wAddrW     =$clog2(wDepth);
	localparam int bAddrW     =(numTile>1)?$clog2(numTile):1;
	localparam int memDepth   =((inChannels+lanes-1)/lanes)*inHeight*inWidth;
	localparam int memAddrW   =$clog2(memDepth);
	localparam int indexW     =$clog2(IN_NUM);
	localparam int rows=9, cols=9;//cialEEngine is square
	localparam int psumWidth      =dataWidth+wWidth+1+$clog2(rows)+1;

	logic clk=0, rst=1;
	always #5 clk=~clk;

	logic        [(dataWidth-1):0]  featureMap[0:(memDepth-1)][0:(lanes-1)];
	logic signed [(wWidth-1):0]     weightROM[0:(wDepth-1)][0:(TILE-1)];
	logic signed [(bWidth-1):0]     biasROM[0:(numTile-1)][0:(TILE-1)];
	logic                           startPulse;

	//########################################
	//##     Two identical input paths      ##
	//########################################
	wire                            refRequest, saRequest;
	wire         [(indexW-1):0]     refIndex, saIndex;
	wire                            refReadEnable, saReadEnable;
	wire         [(memAddrW-1):0]   refReadAddress, saReadAddress;
	logic        [1:0]              refReadPIP, saReadPIP;
	logic        [(dataWidth-1):0]  refReadPipe[0:1][0:(lanes-1)], saReadPipe[0:1][0:(lanes-1)];
	wire                            refInValid, saInValid;
	wire         [(dataWidth-1):0]  refInData, saInData;
	wire         [(wAddrW-1):0]     refWaddr, saWaddr;
	wire         [(bAddrW-1):0]     refBaddr, saBaddr;
	logic signed [(wWidth-1):0]     refWpipe[0:1][0:(TILE-1)], saWpipe[0:1][0:(TILE-1)];
	logic signed [(bWidth-1):0]     refBpipe[0:1][0:(TILE-1)], saBpipe[0:1][0:(TILE-1)];
	wire                            refBusy, refDone, saBusy, saDone;
	wire  signed [(accWidth-1):0]   refOut[0:(OUT_NUM-1)], saOut[0:(OUT_NUM-1)];

	fcInputReader#(.inChannels(inChannels), .inHeight(inHeight), .inWidth(inWidth), .inputLanes(lanes)) refReader(
		.clk(clk), .rst(rst), .requestEn(refRequest), .requestIndex(refIndex),
		.readEnable(refReadEnable), .readAddress(refReadAddress), .readValid(refReadPIP[1]), .readData(refReadPipe[1]),
		.outValid(refInValid), .outData(refInData));
	fcInputReader#(.inChannels(inChannels), .inHeight(inHeight), .inWidth(inWidth), .inputLanes(lanes)) saReader(
		.clk(clk), .rst(rst), .requestEn(saRequest), .requestIndex(saIndex),
		.readEnable(saReadEnable), .readAddress(saReadAddress), .readValid(saReadPIP[1]), .readData(saReadPipe[1]),
		.outValid(saInValid), .outData(saInData));

	fcCore#(.tile(TILE), .inNum(IN_NUM), .outNum(OUT_NUM), .dataWidth(dataWidth), .bWidth(bWidth),
		.accWidth(accWidth), .biasShift(B_SHIFT)) refCore(
		.clk(clk), .rst(rst), .start(startPulse),
		.requestEnable(refRequest), .requestIndex(refIndex), .inValid(refInValid), .inData(refInData),
		.wdata(refWpipe[1]), .bdata(refBpipe[1]), .waddr(refWaddr), .baddr(refBaddr),
		.busy(refBusy), .done(refDone), .outData(refOut));

	//########################################
	//##   fcLayer + its own cialEEngine    ##
	//########################################
	wire                                     arrayWeightLoad, arrayWeightBank, arrayInValid, arrayInBank, arrayInUnsigned, arrayOutValid;
	wire         [($clog2(rows)-1):0]        arrayWeightRow;
	wire signed  [(cols-1):0][(wWidth-1):0]  arrayWeightData;
	wire         [(dataWidth-1):0]           arrayInData[0:(rows-1)];
	wire signed  [(psumWidth-1):0]           arrayOutData[0:(cols-1)];

	fcLayer#(.tile(TILE), .inNum(IN_NUM), .outNum(OUT_NUM), .dataWidth(dataWidth), .bWidth(bWidth),
		.accWidth(accWidth), .biasShift(B_SHIFT), .rows(rows), .arrayCols(cols)) saCore(
		.clk(clk), .rst(rst), .start(startPulse),
		.requestEnable(saRequest), .requestIndex(saIndex), .inValid(saInValid), .inData(saInData),
		.wdata(saWpipe[1]), .bdata(saBpipe[1]), .waddr(saWaddr), .baddr(saBaddr),
		.busy(saBusy), .done(saDone), .outData(saOut),
		.arrayWeightLoad(arrayWeightLoad), .arrayWeightRow(arrayWeightRow), .arrayWeightData(arrayWeightData), .arrayWeightBank(arrayWeightBank),
		.arrayInValid(arrayInValid), .arrayInBank(arrayInBank), .arrayInUnsigned(arrayInUnsigned), .arrayInData(arrayInData),
		.arrayOutValid(arrayOutValid && saBusy), .arrayOutData(arrayOutData));

	cialEEngine#(.N(rows)) engine(
		.clk(clk), .rst(rst),
		.weightLoad(arrayWeightLoad), .weightRow(arrayWeightRow), .weightBank(arrayWeightBank), .weightData(arrayWeightData),
		.inValid(arrayInValid), .inBank(arrayInBank), .inUnsigned(arrayInUnsigned), .inData(arrayInData),
		.outValid(arrayOutValid), .outData(arrayOutData));

	//########################################
	//##   Memory models (2-clock latency)  ##
	//########################################
	always_ff@(posedge clk)begin
		refReadPIP <={refReadPIP[0],(refReadEnable && !rst)};
		saReadPIP  <={saReadPIP[0], (saReadEnable  && !rst)};
		if(refReadEnable) refReadPipe[0] <=featureMap[refReadAddress];
		if(saReadEnable)  saReadPipe[0]  <=featureMap[saReadAddress];
		refReadPipe[1] <=refReadPipe[0];
		saReadPipe[1]  <=saReadPipe[0];
		refWpipe[0] <=weightROM[refWaddr]; refWpipe[1] <=refWpipe[0];
		saWpipe[0]  <=weightROM[saWaddr];  saWpipe[1]  <=saWpipe[0];
		refBpipe[0] <=biasROM[refBaddr];   refBpipe[1] <=refBpipe[0];
		saBpipe[0]  <=biasROM[saBaddr];    saBpipe[1]  <=saBpipe[0];
	end

	//##################################################
	int refCycles, saCycles, errors;
	logic refFinished, saFinished;

	initial begin
		void'($urandom(SEED));
		errors =0;
		startPulse =0;
		repeat(5) @(posedge clk);
		rst =0;
		repeat(3) @(posedge clk);
		for(int run=0; run<RUNS; run++)begin
			//New random contents every run (run 0 uses ReLU-like sparse inputs)
			for(int a=0; a<memDepth; a++)
				for(int l=0; l<lanes; l++) featureMap[a][l] =(run==0 && $urandom_range(1,0))?8'd0:8'($urandom);
			for(int a=0; a<wDepth; a++)
				for(int l=0; l<TILE; l++) weightROM[a][l] =8'(int'($urandom_range(2*W_RANGE-1,0))-W_RANGE);
			for(int a=0; a<numTile; a++)
				for(int l=0; l<TILE; l++) biasROM[a][l] =8'($urandom);
			@(negedge clk) startPulse =1;
			@(negedge clk) startPulse =0;
			refCycles=0; saCycles=0; refFinished=0; saFinished=0;
			while(!(refFinished && saFinished))begin
				@(posedge clk);
				if(!refFinished) refCycles++;
				if(!saFinished)  saCycles++;
				if(refDone) refFinished=1;
				if(saDone)  saFinished=1;
				if(refCycles>100000) $fatal(1,"timeout");
			end
			repeat(2) @(posedge clk);
			for(int n=0; n<OUT_NUM; n++) if(refOut[n]!==saOut[n])begin
				$display("run %0d out[%0d]: ref=%0d sa=%0d",run,n,refOut[n],saOut[n]);
				errors++;
			end
			$display("run %0d out[0..2]=%0d,%0d,%0d | cycles ref=%0d sa=%0d",
				run,saOut[0],saOut[1],saOut[2],refCycles,saCycles);
		end
		if(errors==0) $display("PASS: fcLayer matches fcCore bit-exactly (%0d runs)",RUNS);
		else          $display("FAIL: %0d mismatches",errors);
		$finish;
	end
endmodule
