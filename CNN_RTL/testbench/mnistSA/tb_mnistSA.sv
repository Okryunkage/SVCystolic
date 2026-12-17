`timescale 1ns/1ps

//Simulation-only rngSource: xorshift32, one bit per clock.
//The repository has no rngSource module (dropChannelMask instantiates one), so the
//testbench supplies this model. Both instances start from the same state.
module rngSource(
	input  logic clk, rst,
	output logic randomBit,
	output logic randomValid);
	logic[31:0] state;
	assign randomBit   =state[0];
	assign randomValid =!rst;
	always_ff@(posedge clk)begin
		if(rst) state <=32'h1234_5678;
		else begin
			state <=state^(state<<13);
			state <=(state^(state<<13))^((state^(state<<13))>>17)^
				(((state^(state<<13))^((state^(state<<13))>>17))<<5);
		end
	end
endmodule

//End-to-end check: mnistBRAMTOP with convCore (systolicConv=0) vs convCoreSA (systolicConv=1).
//Same random image and parameter files; scores, prediction and masks must match exactly.
module tb_mnistSA#(
	parameter     PARAM_DIR ="data",
	parameter int IMAGES    =3,
	parameter int SEED      =1);
	//##################################################
	logic clk=0, rst=1;
	always #5 clk=~clk;

	logic        start, mcMode, imgWriteEnable;
	logic [9:0]  imgWriteAddress;
	logic [7:0]  imgWriteData;

	wire         refReady, refLoaded, refLoadError, refBusy, refDone, refResult;
	wire  [3:0]  refPrediction;
	wire  signed[31:0] refScores[0:9];
	wire  [7:0]  refMask1;
	wire  [15:0] refMask2;

	wire         saReady, saLoaded, saLoadError, saBusy, saDone, saResult;
	wire  [3:0]  saPrediction;
	wire  signed[31:0] saScores[0:9];
	wire  [7:0]  saMask1;
	wire  [15:0] saMask2;

	mnistBRAMTOP#(.systolicConv(1'b0), .parameterDir(PARAM_DIR)) refTop(
		.clk(clk), .rst(rst), .start(start), .mcMode(mcMode), .modelSel(1'b0),
		.imgWriteEnable(imgWriteEnable), .imgWriteAddress(imgWriteAddress), .imgWriteData(imgWriteData),
		.imgReady(refReady), .imgLoaded(refLoaded), .imgLoadError(refLoadError),
		.busy(refBusy), .done(refDone), .resultValid(refResult), .prediction(refPrediction), .scores(refScores),
		.usedMask1(refMask1), .usedMask2(refMask2));

	mnistBRAMTOP#(.systolicConv(1'b1), .parameterDir(PARAM_DIR)) saTop(
		.clk(clk), .rst(rst), .start(start), .mcMode(mcMode), .modelSel(1'b0),
		.imgWriteEnable(imgWriteEnable), .imgWriteAddress(imgWriteAddress), .imgWriteData(imgWriteData),
		.imgReady(saReady), .imgLoaded(saLoaded), .imgLoadError(saLoadError),
		.busy(saBusy), .done(saDone), .resultValid(saResult), .prediction(saPrediction), .scores(saScores),
		.usedMask1(saMask1), .usedMask2(saMask2));

	//##################################################
	int errors, refCycles, saCycles;
	logic refFinished, saFinished;

	task automatic loadImage(input int seed);
		void'($urandom(seed));
		for(int a=0; a<784; a++)begin
			@(negedge clk);
			imgWriteEnable  =1;
			imgWriteAddress =10'(a);
			imgWriteData    =8'(int'($urandom_range(127,0))-32);//Normalized int8 pixels, mostly positive
		end
		@(negedge clk) imgWriteEnable =0;
		repeat(2) @(posedge clk);
		if(!refLoaded || !saLoaded) $fatal(1,"image not loaded");
	endtask

	task automatic infer(input logic mc, input int image);
		@(negedge clk);
		mcMode =mc;
		start  =1;
		@(negedge clk) start =0;
		refCycles=0; saCycles=0; refFinished=0; saFinished=0;
		while(!(refFinished && saFinished))begin
			@(posedge clk);
			if(!refFinished) refCycles++;
			if(!saFinished)  saCycles++;
			if(refDone) refFinished=1;
			if(saDone)  saFinished=1;
			if(refCycles>1000000) $fatal(1,"timeout");
		end
		for(int i=0; i<10; i++) if(refScores[i]!==saScores[i])begin
			$display("image %0d mc=%0d score[%0d]: ref=%0d sa=%0d",image,mc,i,refScores[i],saScores[i]);
			errors++;
		end
		if(refPrediction!==saPrediction || refMask1!==saMask1 || refMask2!==saMask2)begin
			$display("image %0d mc=%0d prediction/mask mismatch",image,mc);
			errors++;
		end
		$display("image %0d mc=%0d pred=%0d masks=%h/%h scores[0..2]=%0d,%0d,%0d | cycles ref=%0d sa=%0d speedup=%0.2fx",
			image,mc,saPrediction,saMask1,saMask2,saScores[0],saScores[1],saScores[2],
			refCycles,saCycles,real'(refCycles)/real'(saCycles));
	endtask

	initial begin
		errors=0;
		{start,mcMode,imgWriteEnable} ='0;
		imgWriteAddress ='0;
		imgWriteData ='0;
		repeat(5) @(posedge clk);
		rst =0;
		repeat(3) @(posedge clk);
		for(int image=0; image<IMAGES; image++)begin
			loadImage(SEED*100+image);
			infer(1'b0, image);//Deterministic
			infer(1'b1, image);//MC: both instances start together, so the RNG gives the same masks
		end
		if(errors==0) $display("PASS: systolicConv=1 matches systolicConv=0 (%0d images, deterministic + MC)",IMAGES);
		else          $display("FAIL: %0d mismatches",errors);
		$finish;
	end
endmodule
