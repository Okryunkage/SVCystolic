`timescale 1ns/1ps

//cialEEngine: weight-stationary systolic array built from the proposed PE and the modified DiP path
//(ip/systolic: proposed.v, rtlREV/pe/CPA_FSA.v, rtlREV/elem/*).
//
//  N x N PEs (N=9: one row per 3x3 kernel tap / FC input, columns = output channels).
//
//  Data path (modified DiP): inputs move DOWN together with the partial sums, one row per clock.
//    PE(r,c) takes its input from PE(r-1, (c+stride)%N) with stride=N/2+1 (DiP uses stride 1).
//    Every wire spans N/2-1 or N/2+1 columns instead of DiP's 1-column wires plus one N-1 wrap-around.
//    Because input and partial sum travel at the same speed, a pixel sits in ONE row at a time across
//    all columns: no input skew registers and no output deskew registers.
//    PE(r,c) meets input tap k=(c+stride*r)%N, so it must hold weight W[k][c] (diagonal placement).
//    stride and N are coprime, so every column meets every tap exactly once.
//
//  PE arithmetic (proposed carry-save PE):
//    radix-4 Booth encoder on the weight -> partial products -> dadda8 tree -> two vectors (no CPA).
//    The partial sum travels down as two vectors; each PE only compresses with csa (3:2) stages.
//    One carry-propagate adder (bka) per column, at the bottom.
//
//  Unsigned data (conv2, FC): the multiplier is signed 8x8, so x is sent as x-128 (MSB flipped) and
//  the PE adds w*128 as one more carry-save vector: (x-128)*w + 128*w = x*w. Padding (x=0) gives 0.
//
//  Two weight banks per PE: weightBank selects the bank written, inBank travels down with each pixel
//  and selects the bank it multiplies with, so the next weights can be loaded while the array runs.
//  inUnsigned travels down with each pixel the same way.
//
//Timing: inData[0:N-1] (tap k on index k) enters in clock T; outData[0:N-1] appears in clock T+N+1 with outValid.
module cialPE#(
	parameter int psumWidth=22)(
	//##################################################
	input       logic                          clk, rst,
	input       logic                          weightLoad,//Write weightIn into bank weightBank
	input       logic                          weightBank,
	input       logic signed [7:0]             weightIn,

	input       logic                          readBank,//Bank used by the pixel currently in this row
	input       logic                          unsignedIn,//Data is unsigned 0..255

	input       logic        [7:0]             dataIn,//From PE(r-1,(c+stride)%N), or the top edge
	input       logic signed [(psumWidth-1):0] psumIn0, psumIn1,//Carry-save partial sum from PE(r-1,c)

	output      logic        [7:0]             dataOut,//Registered dataIn for the next row
	output      logic signed [(psumWidth-1):0] psumOut0, psumOut1);//Registered carry-save partial sum
	//##################################################
	logic signed [7:0]             weight[0:1];//Two stationary weight banks
	logic signed [7:0]             weightSel;
	logic        [7:0]             multiplicand;//Signed view of the data (MSB flipped for unsigned data)
	logic        [11:0]            boothCode;
	logic        [35:0]            partialBus;
	logic        [6:0]             correction;
	logic        [15:0]            product0, product1;//Product = signed(product0)+signed(product1)
	logic signed [(psumWidth-1):0] offsetTerm;//w*128 for unsigned data, else 0
	logic        [(psumWidth-1):0] sum1, carry1, sum2, carry2, sum3, carry3;

	always_comb begin
		weightSel    =weight[readBank];
		multiplicand =unsignedIn?{~dataIn[7],dataIn[6:0]}:dataIn;
		offsetTerm   =unsignedIn?(psumWidth'(weightSel)<<<7):'0;
	end

	//Proposed multiplier: Booth encoding on the weight, Dadda tree, two output vectors (ip/systolic mulTOP)
	booth_encoder#(8) boothEncoder(.multiplier(weightSel), .result(boothCode));
	ppgen#(8)         ppGenerator(.encbus(boothCode), .multiplicand(multiplicand), .ppbus(partialBus), .correction(correction));
	dadda8            reductionTree(.ppbus(partialBus), .cor(correction), .out0(product0), .out1(product1));

	//Carry-save accumulation: 5 vectors -> 2 with three csa stages (carry outputs are shifted left by one)
	csa#(psumWidth) csaStage1(.A(psumWidth'($signed(product0))), .B(psumWidth'($signed(product1))), .C(offsetTerm), .sum(sum1), .cout(carry1));
	csa#(psumWidth) csaStage2(.A(sum1), .B({carry1[(psumWidth-2):0],1'b0}), .C(psumIn0), .sum(sum2), .cout(carry2));
	csa#(psumWidth) csaStage3(.A(sum2), .B({carry2[(psumWidth-2):0],1'b0}), .C(psumIn1), .sum(sum3), .cout(carry3));

	always_ff@(posedge clk)begin
		if(rst)             {weight[0],weight[1]} <='0;
		else if(weightLoad) weight[weightBank] <=weightIn;
	end

	//Data registers carry no reset: validity is tracked in cialEEngine.
	always_ff@(posedge clk)begin
		dataOut  <=dataIn;
		psumOut0 <=sum3;
		psumOut1 <={carry3[(psumWidth-2):0],1'b0};
	end
endmodule

module cialEEngine#(
	parameter int N=9,//Rows = columns (the modified DiP path needs a square array)
	parameter int psumWidth =8+8+1+((N>1)?$clog2(N):0)+1,//Unsigned 8-bit data x signed 8-bit weight, N products
	localparam int stride   =N/2+1,//Input rotation per row (DiP: 1)
	localparam int rowIdxW  =(N>1)?$clog2(N):1,
	localparam int latency  =N+1)(
	//##################################################
	input       logic                                clk, rst,

	input       logic                                weightLoad,//Load one weight word this clock
	input       logic [(rowIdxW-1):0]                weightRow,//Tap k of the word (paramMEM row); placed on the diagonal (c+stride*r)%N==k
	input       logic                                weightBank,//Bank to write
	input       logic signed [(N-1):0][7:0]          weightData,//One weight per column

	input       logic                                inValid,
	input       logic                                inBank,//Weight bank this pixel uses
	input       logic                                inUnsigned,//Data of this pixel is unsigned 0..255
	input       logic [7:0]                          inData[0:(N-1)],//Tap k on index k, all for the same pixel

	output wire logic                                outValid,
	output      logic signed [(psumWidth-1):0]       outData[0:(N-1)]);//Column sums of the pixel that entered latency clocks ago
	//##################################################

	//########################################
	//##         PE interconnection         ##
	//########################################
	//Each PE's outputs live in its generate block (ROW[r].COLUMN[c].dataNext/psumNext0/psumNext1);
	//the next row reaches them by name, like c[i].r[j].inP in proposed.v.
	logic        [(N-1):0]           rowBank;//[r]: bank of the pixel in row r
	logic        [(N-1):0]           rowUnsigned;//[r]: data mode of the pixel in row r
	logic        [(N-2):0]           bankPIP, unsignedPIP;
	wire         [(psumWidth-1):0]   columnSum[0:(N-1)];

	//########################################
	//##          Valid  Tracking           ##
	//########################################
	logic        [(latency-1):0]     validPIP;//inValid delayed by the array latency

	assign outValid =validPIP[latency-1] && !rst;

	always_ff@(posedge clk)begin
		if(rst)begin
			validPIP    <='0;
			bankPIP     <='0;
			unsignedPIP <='0;
		end
		else begin
			validPIP    <={validPIP[(latency-2):0],inValid};
			bankPIP     <={bankPIP[((N>2)?(N-3):0):0],inBank};
			unsignedPIP <={unsignedPIP[((N>2)?(N-3):0):0],inUnsigned};
		end
	end

	//A pixel is in row r r clocks after it entered, so its bank and data mode are the inputs delayed r clocks.
	always_comb begin
		rowBank[0]     =inBank;
		rowUnsigned[0] =inUnsigned;
		for(int r=1; r<N; r++)begin
			rowBank[r]     =bankPIP[r-1];
			rowUnsigned[r] =unsignedPIP[r-1];
		end
	end

	//########################################
	//##              PE  Grid              ##
	//########################################
	for(genvar r=0; r<N; r=r+1)begin:ROW
		for(genvar c=0; c<N; c=c+1)begin:COLUMN
			localparam int tap =(c+stride*r)%N;//Input tap this PE meets
			wire        [7:0]             dataIn, dataNext;
			wire signed [(psumWidth-1):0] psumIn0, psumIn1, psumNext0, psumNext1;
			if(r==0)begin:topEdge
				assign dataIn  =inData[c];
				assign psumIn0 ='0;
				assign psumIn1 ='0;
			end
			else begin:fromAbove
				assign dataIn  =ROW[r-1].COLUMN[(c+stride)%N].dataNext;//Modified DiP path (DiP: column c+1)
				assign psumIn0 =ROW[r-1].COLUMN[c].psumNext0;
				assign psumIn1 =ROW[r-1].COLUMN[c].psumNext1;
			end
			cialPE#(.psumWidth(psumWidth)) peCell(
				.clk(clk), .rst(rst),
				.weightLoad(weightLoad && (weightRow==rowIdxW'(tap))), .weightBank(weightBank), .weightIn(weightData[c]),
				.readBank(rowBank[r]), .unsignedIn(rowUnsigned[r]),
				.dataIn(dataIn), .psumIn0(psumIn0), .psumIn1(psumIn1),
				.dataOut(dataNext), .psumOut0(psumNext0), .psumOut1(psumNext1));
		end
	end

	//########################################
	//##     Column bottom: one CPA each    ##
	//########################################
	for(genvar c=0; c<N; c=c+1)begin:COLUMN_ADDER
		wire carryOut;
		bka#(psumWidth) finalAdder(.a(ROW[N-1].COLUMN[c].psumNext0), .b(ROW[N-1].COLUMN[c].psumNext1), .cin(1'b0), .sum(columnSum[c]), .cout(carryOut));
		always_ff@(posedge clk) outData[c] <=$signed(columnSum[c]);//No reset: validity travels in validPIP
	end

	//##################################################
	`ifndef SYNTHESIS
	function automatic int gcd(input int a, input int b);
		while(b!=0)begin
			int t=b; b=a%b; a=t;
		end
		return a;
	endfunction
	initial begin
		if(N<3 || gcd(stride,N)!=1)
			$fatal(1,"cialEEngine needs N>=3 with N/2+1 and N coprime (every column must meet every tap)");
		if(psumWidth<8+8+1+$clog2(N))
			$fatal(1,"cialEEngine psumWidth too small for N products");
	end
	`endif
endmodule
