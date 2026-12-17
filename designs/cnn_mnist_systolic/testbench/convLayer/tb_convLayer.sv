`timescale 1ns/1ps

//Bit-exact comparison: convInputReader+convCore (reference) vs convLayer (systolic).
//Both cores read the same random feature map and the same random weights/biases, run with the
//same random channel mask, and every pooled write (address + data) must match in order.
//Override the layer shape with -G<PARAM>=<value>.
module tb_convLayer#(
	parameter int TILE=8, IN_CH=8, OUT_CH=16, H=14, W=14, LANES=8,
	parameter bit IN_SIGNED=1'b0,
	parameter int RQ_SHIFT=8, B_SHIFT=5,
	parameter int POOL_K=2, POOL_S=2,
	parameter int W_RANGE=48,//Random weights are drawn from -W_RANGE..W_RANGE-1
	parameter int RUNS=3,
	parameter int SEED=1);
	//##################################################
	localparam int dataWidth  =8, wWidth=8, bWidth=8, accWidth=32, actWidth=8;
	localparam int kernelH    =3, kernelW=3;
	localparam int convH      =H, convW=W;
	localparam int outH       =((convH-POOL_K)/POOL_S)+1;
	localparam int outW       =((convW-POOL_K)/POOL_S)+1;
	localparam int numTile    =OUT_CH/TILE;
	localparam int totalKSize =IN_CH*kernelH*kernelW;
	localparam int wDepth     =numTile*totalKSize;
	localparam int wAddrW     =(wDepth>1)?$clog2(wDepth):1;
	localparam int bAddrW     =(numTile>1)?$clog2(numTile):1;
	localparam int memDepth   =((IN_CH+LANES-1)/LANES)*H*W;
	localparam int memAddrW   =(memDepth>1)?$clog2(memDepth):1;
	localparam int outDepth   =numTile*outH*outW;
	localparam int outAddrW   =(outDepth>1)?$clog2(outDepth):1;
	localparam int termIdxW   =(totalKSize>1)?$clog2(totalKSize):1;
	localparam int rowW       =(convH>1)?$clog2(convH):1;
	localparam int colW       =(convW>1)?$clog2(convW):1;

	logic clk=0, rst=1;
	always #5 clk=~clk;

	//########################################
	//##          Shared  contents          ##
	//########################################
	logic        [(dataWidth-1):0]               featureMap[0:(memDepth-1)][0:(LANES-1)];
	logic signed [(TILE-1):0][(wWidth-1):0]      weightROM[0:(wDepth-1)];
	logic signed [(TILE-1):0][(bWidth-1):0]      biasROM[0:(numTile-1)];
	logic        [(OUT_CH-1):0]                  mask;
	logic                                        startPulse;

	//########################################
	//##     Reference: reader + convCore   ##
	//########################################
	wire                                         refRequestEnable;
	wire         [(termIdxW-1):0]                refRequestTerm;
	wire         [(rowW-1):0]                    refRequestRow;
	wire         [(colW-1):0]                    refRequestColumn;
	wire                                         refReadEnable;
	wire         [(memAddrW-1):0]                refReadAddress;
	logic        [1:0]                           refReadPIP;
	logic        [(dataWidth-1):0]               refReadPipe[0:1][0:(LANES-1)];
	wire                                         refInValid;
	wire         [(dataWidth-1):0]               refInData;
	wire         [(wAddrW-1):0]                  refWaddr;
	wire         [(bAddrW-1):0]                  refBaddr;
	logic signed [(TILE-1):0][(wWidth-1):0]      refWdata, refWpipe;
	logic signed [(TILE-1):0][(bWidth-1):0]      refBdata, refBpipe;
	wire                                         refBusy, refDone, refWrite;
	wire         [(outAddrW-1):0]                refWriteAddress;
	wire         [(actWidth-1):0]                refOutData[0:(TILE-1)];

	convInputReader#(
		.inChannels(IN_CH), .inHeight(H), .inWidth(W), .inputLanes(LANES), .dataWidth(dataWidth),
		.kernelH(kernelH), .kernelW(kernelW), .strideH(1), .strideW(1), .padH(1), .padW(1))
		refReader(
		.clk(clk), .rst(rst), .requestEnable(refRequestEnable), .requestTerm(refRequestTerm),
		.requestRow(refRequestRow), .requestColumn(refRequestColumn),
		.readEnable(refReadEnable), .readAddress(refReadAddress),
		.readValid(refReadPIP[1]), .readData(refReadPipe[1]),
		.outValid(refInValid), .outData(refInData));

	convCore#(
		.tile(TILE), .inChannels(IN_CH), .outChannels(OUT_CH), .inHeight(H), .inWidth(W),
		.kernelH(kernelH), .kernelW(kernelW), .strideH(1), .strideW(1), .padH(1), .padW(1),
		.dataWidth(dataWidth), .wWidth(wWidth), .bWidth(bWidth), .accWidth(accWidth), .actWidth(actWidth),
		.requantShift(RQ_SHIFT), .biasShift(B_SHIFT), .inSigned(IN_SIGNED),
		.poolKernelSize(POOL_K), .poolStride(POOL_S))
		refCore(
		.clk(clk), .rst(rst), .start(startPulse), .channelMask(mask),
		.requestEnable(refRequestEnable), .requestTerm(refRequestTerm),
		.requestRow(refRequestRow), .requestColumn(refRequestColumn),
		.inValid(refInValid), .inData(refInData),
		.wdata(refWdata), .bdata(refBdata), .waddr(refWaddr), .baddr(refBaddr),
		.busy(refBusy), .done(refDone),
		.outWriteEnable(refWrite), .outWriteAddress(refWriteAddress), .outData(refOutData));

	//########################################
	//##       Systolic: convLayer         ##
	//########################################
	wire                                         saReadEnable;
	wire         [(memAddrW-1):0]                saReadAddress;
	logic        [1:0]                           saReadPIP;
	logic        [(dataWidth-1):0]               saReadPipe[0:1][0:(LANES-1)];
	wire         [(wAddrW-1):0]                  saWaddr;
	wire         [(bAddrW-1):0]                  saBaddr;
	logic signed [(TILE-1):0][(wWidth-1):0]      saWdata, saWpipe;
	logic signed [(TILE-1):0][(bWidth-1):0]      saBdata, saBpipe;
	wire                                         saBusy, saDone, saWrite;
	wire         [(outAddrW-1):0]                saWriteAddress;
	wire         [(actWidth-1):0]                saOutData[0:(TILE-1)];
	//The array is outside convLayer (shared in the real top); this test gives it its own cialEEngine.
	localparam int engineN   =kernelH*kernelW;
	localparam int psumWidth =dataWidth+wWidth+1+$clog2(engineN)+1;
	wire                                         arrayWeightLoad, arrayWeightBank, arrayInValid, arrayInBank, arrayInUnsigned, arrayOutValid;
	wire         [($clog2(engineN)-1):0]         arrayWeightRow;
	wire signed  [(TILE-1):0][(wWidth-1):0]      arrayWeightData;
	wire         [(dataWidth-1):0]               arrayInData[0:(engineN-1)];
	wire signed  [(psumWidth-1):0]               engineOut[0:(engineN-1)];
	wire signed  [(psumWidth-1):0]               arrayOutData[0:(TILE-1)];
	for(genvar c=0; c<TILE; c=c+1)begin:LAYER_COLUMNS
		assign arrayOutData[c] =engineOut[c];
	end

	cialEEngine#(.N(engineN)) engine(
		.clk(clk), .rst(rst),
		.weightLoad(arrayWeightLoad), .weightRow(arrayWeightRow), .weightBank(arrayWeightBank),
		.weightData({{(engineN-TILE){8'sd0}},arrayWeightData}),
		.inValid(arrayInValid), .inBank(arrayInBank), .inUnsigned(arrayInUnsigned), .inData(arrayInData),
		.outValid(arrayOutValid), .outData(engineOut));

	convLayer#(
		.tile(TILE), .inChannels(IN_CH), .outChannels(OUT_CH), .inHeight(H), .inWidth(W),
		.kernelH(kernelH), .kernelW(kernelW), .inputLanes(LANES),
		.dataWidth(dataWidth), .wWidth(wWidth), .bWidth(bWidth), .accWidth(accWidth), .actWidth(actWidth),
		.requantShift(RQ_SHIFT), .biasShift(B_SHIFT), .inSigned(IN_SIGNED),
		.poolKernelSize(POOL_K), .poolStride(POOL_S))
		saCore(
		.clk(clk), .rst(rst), .start(startPulse), .channelMask(mask),
		.readEnable(saReadEnable), .readAddress(saReadAddress),
		.readValid(saReadPIP[1]), .readData(saReadPipe[1]),
		.wdata(saWdata), .bdata(saBdata), .waddr(saWaddr), .baddr(saBaddr),
		.busy(saBusy), .done(saDone),
		.outWriteEnable(saWrite), .outWriteAddress(saWriteAddress), .outData(saOutData),
		.arrayWeightLoad(arrayWeightLoad), .arrayWeightRow(arrayWeightRow), .arrayWeightData(arrayWeightData), .arrayWeightBank(arrayWeightBank),
		.arrayInValid(arrayInValid), .arrayInBank(arrayInBank), .arrayInUnsigned(arrayInUnsigned), .arrayInData(arrayInData),
		.arrayOutValid(arrayOutValid), .arrayOutData(arrayOutData));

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
		//paramMEM: always enabled, 2-clock latency, out-of-range reads return 0
		refWpipe <=(int'(refWaddr)<wDepth)?weightROM[refWaddr]:'0;
		saWpipe  <=(int'(saWaddr) <wDepth)?weightROM[saWaddr] :'0;
		refBpipe <=(int'(refBaddr)<numTile)?biasROM[refBaddr]:'0;
		saBpipe  <=(int'(saBaddr) <numTile)?biasROM[saBaddr] :'0;
		refWdata <=refWpipe;  saWdata <=saWpipe;
		refBdata <=refBpipe;  saBdata <=saBpipe;
	end

	//########################################
	//##        Output  capture/compare     ##
	//########################################
	localparam int recordW =outAddrW+TILE*actWidth;
	logic [(recordW-1):0] refRecords[$], saRecords[$];

	function automatic logic[(recordW-1):0] pack(input logic[(outAddrW-1):0] a, input logic[(actWidth-1):0] d[0:(TILE-1)]);
		logic[(recordW-1):0] r;
		r[(recordW-1)-:outAddrW] =a;
		for(int l=0; l<TILE; l++) r[l*actWidth+:actWidth] =d[l];
		return r;
	endfunction

	always@(posedge clk)begin
		if(!rst && refWrite) refRecords.push_back(pack(refWriteAddress,refOutData));
		if(!rst && saWrite)  saRecords.push_back(pack(saWriteAddress,saOutData));
	end

	//##################################################
	int refCycles, saCycles, errors, nonZero, saturated;
	logic refFinished, saFinished;

	initial begin
		void'($urandom(SEED));
		for(int a=0; a<memDepth; a++)
			for(int l=0; l<LANES; l++) featureMap[a][l] =8'($urandom);
		for(int a=0; a<wDepth; a++)
			for(int l=0; l<TILE; l++) weightROM[a][l] =8'(int'($urandom_range(2*W_RANGE-1,0))-W_RANGE);
		for(int a=0; a<numTile; a++)
			for(int l=0; l<TILE; l++) biasROM[a][l] =8'($urandom);
		errors =0;
		startPulse =0;
		mask ='1;
		repeat(5) @(posedge clk);
		rst =0;
		repeat(3) @(posedge clk);

		for(int run=0; run<RUNS; run++)begin
			//Run 0 keeps every channel; later runs drop random channels.
			if(run==0) mask ='1;
			else for(int c=0; c<OUT_CH; c++) mask[c] =($urandom_range(3,0)!=0);
			refRecords.delete();
			saRecords.delete();
			@(negedge clk) startPulse =1;
			@(negedge clk) startPulse =0;
			refCycles=0; saCycles=0; refFinished=0; saFinished=0;
			while(!(refFinished && saFinished))begin
				@(posedge clk);
				if(!refFinished) refCycles++;
				if(!saFinished)  saCycles++;
				if(refDone) refFinished=1;
				if(saDone)  saFinished=1;
				if(refCycles>2000000) $fatal(1,"timeout");
			end
			repeat(3) @(posedge clk);

			nonZero=0; saturated=0;
			if(refRecords.size()!=outDepth || saRecords.size()!=outDepth)begin
				$display("run %0d: write count ref=%0d sa=%0d expected=%0d",
					run,refRecords.size(),saRecords.size(),outDepth);
				errors++;
			end
			for(int i=0; i<refRecords.size() && i<saRecords.size(); i++)begin
				if(refRecords[i]!==saRecords[i])begin
					if(errors<10) $display("run %0d write %0d: ref=%h sa=%h",run,i,refRecords[i],saRecords[i]);
					errors++;
				end
				for(int l=0; l<TILE; l++)begin
					if(refRecords[i][l*actWidth+:actWidth]!=0)  nonZero++;
					if(refRecords[i][l*actWidth+:actWidth]=='1) saturated++;
				end
			end
			$display("run %0d mask=%h writes=%0d nonzero=%0d saturated=%0d | cycles ref=%0d sa=%0d speedup=%0.2fx",
				run,mask,refRecords.size(),nonZero,saturated,refCycles,saCycles,real'(refCycles)/real'(saCycles));
		end

		if(errors==0) $display("PASS: convLayer matches convCore bit-exactly (%0d runs)",RUNS);
		else          $display("FAIL: %0d mismatches",errors);
		$finish;
	end
endmodule
