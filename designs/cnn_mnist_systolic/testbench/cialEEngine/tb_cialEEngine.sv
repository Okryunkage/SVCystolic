`timescale 1ns/1ps

//cialEEngine checks
//  1. cialPE exhaustive: every weight x every data value, signed and unsigned mode, with a random
//     carry-save partial sum coming in: psumOut0+psumOut1 must equal psumIn0+psumIn1+x*w.
//  2. cialEEngine random: random weights in both banks, random pixels with random bank and mode,
//     one pixel per clock; every output column must equal sum_k x[k]*W[bank][k][c].
module tb_cialEEngine#(
	parameter int N=9,
	parameter int PIXELS=2000,
	parameter int SEED=1,
	parameter int MODES=2);
	//##################################################
	localparam int psumWidth =8+8+1+$clog2(N)+1;
	localparam int rowIdxW   =$clog2(N);

	logic clk=0, rst=1;
	always #5 clk=~clk;
	int errors=0;

	//########################################
	//##      1. Single PE, exhaustive      ##
	//########################################
	logic                          peUnsigned;
	logic signed [7:0]             peWeight;
	logic        [7:0]             peData;
	logic signed [(psumWidth-1):0] peIn0, peIn1;
	wire         [7:0]             peDataOut;
	wire  signed [(psumWidth-1):0] peOut0, peOut1;

	cialPE#(.psumWidth(psumWidth)) pe(
		.clk(clk), .rst(rst),
		.weightLoad(1'b1), .weightBank(1'b0), .weightIn(peWeight),
		.readBank(1'b0), .unsignedIn(peUnsigned),
		.dataIn(peData), .psumIn0(peIn0), .psumIn1(peIn1),
		.dataOut(peDataOut), .psumOut0(peOut0), .psumOut1(peOut1));

	//########################################
	//##        2. Whole engine, random     ##
	//########################################
	logic                          weightLoad, weightBank, inValid, inBank, inUnsigned;
	logic        [(rowIdxW-1):0]   weightRow;
	logic signed [(N-1):0][7:0]    weightData;
	logic        [7:0]             inData[0:(N-1)];
	wire                           outValid;
	wire  signed [(psumWidth-1):0] outData[0:(N-1)];

	cialEEngine#(.N(N)) engine(
		.clk(clk), .rst(rst),
		.weightLoad(weightLoad), .weightRow(weightRow), .weightBank(weightBank), .weightData(weightData),
		.inValid(inValid), .inBank(inBank), .inUnsigned(inUnsigned), .inData(inData),
		.outValid(outValid), .outData(outData));

	logic signed [7:0]             weights[0:1][0:(N-1)][0:(N-1)];//[bank][tap][column]
	logic signed [(psumWidth-1):0] expected[0:(PIXELS-1)][0:(N-1)];//[pixel][column]
	int checked=0;

	always@(posedge clk)begin
		if(!rst && outValid)begin
			for(int c=0; c<N; c++) if(outData[c]!==expected[checked][c])begin
				if(errors<10) $display("engine pixel %0d column %0d: expected %0d got %0d",checked,c,expected[checked][c],outData[c]);
				errors++;
			end
			checked++;
		end
	end

	//##################################################
	initial begin
		void'($urandom(SEED));
		{weightLoad,weightBank,inValid,inBank,inUnsigned} ='0;
		weightRow ='0; weightData ='0;
		for(int k=0; k<N; k++) inData[k] ='0;
		repeat(3) @(posedge clk);
		rst =0;

		//1. Single PE: weightLoad is held high, so the weight written at an edge is used after it.
		for(int mode=0; mode<MODES; mode++)
			for(int w=0; w<256; w++)
				for(int x=0; x<256; x++)begin
					logic signed [(psumWidth-1):0] want, got;
					@(negedge clk);
					peWeight=8'(w); peUnsigned=mode[0];
					@(negedge clk);
					peData=8'(x);
					peIn0=psumWidth'($urandom); peIn1=psumWidth'($urandom);
					@(posedge clk); #1;
					want =peIn0+peIn1+(mode?psumWidth'(x):psumWidth'($signed(8'(x))))*psumWidth'($signed(8'(w)));
					got  =peOut0+peOut1;
					if(got!==want)begin
						if(errors<10) $display("PE mode=%0d w=%0d x=%0d: expected %0d got %0d",mode,$signed(8'(w)),x,want,got);
						errors++;
					end
				end
		$display("PE exhaustive check done (2 x 256 x 256), errors so far: %0d",errors);

		//2. Engine: fill both banks, then stream pixels one per clock.
		for(int b=0; b<2; b++)
			for(int k=0; k<N; k++)begin
				@(negedge clk);
				weightLoad=1; weightBank=b[0]; weightRow=rowIdxW'(k);
				for(int c=0; c<N; c++)begin
					weights[b][k][c]=8'($urandom);
					weightData[c]=weights[b][k][c];
				end
			end
		@(negedge clk) weightLoad=0;
		for(int p=0; p<PIXELS; p++)begin
			@(negedge clk);
			inValid=1; inBank=$urandom_range(1,0);
			if(p%500==0) inUnsigned=~inUnsigned;//Mode changes while earlier pixels are still in the array
			for(int k=0; k<N; k++) inData[k]=8'($urandom);
			for(int c=0; c<N; c++)begin
				expected[p][c]='0;
				for(int k=0; k<N; k++)
					expected[p][c]+=(inUnsigned?psumWidth'(inData[k]):psumWidth'($signed(inData[k])))*psumWidth'(weights[inBank][k][c]);
			end
		end
		@(negedge clk) inValid=0;
		repeat(N+5) @(posedge clk);

		if(checked!=PIXELS)begin
			$display("engine produced %0d of %0d outputs",checked,PIXELS);
			errors++;
		end
		if(errors==0) $display("PASS: cialPE exhaustive and cialEEngine random (%0d pixels) match",PIXELS);
		else          $display("FAIL: %0d mismatches",errors);
		$finish;
	end
endmodule
