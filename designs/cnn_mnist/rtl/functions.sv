`timescale 1ns/1ps

module requantUsign#(
	parameter int number  =128, parameter int number1 =number-1,
	parameter int inWidth  =32, parameter int inWidth1 =inWidth-1,
	parameter int outWidth =12, parameter int outWidth1 =outWidth-1,
	parameter int shift    =10)(
	//shift to match the scale of fixed-point parameter
	input wire logic signed[inWidth1:0]  inData[0:number1],
	output     logic       [outWidth1:0] outData[0:number1]);

	integer n; //verilog-form
	logic signed[inWidth1:0]  inElement;
	logic signed[inWidth1:0]  shifted;
	logic       [outWidth1:0] clipped;

	always_comb begin
		for(n=0;n<number;n=n+1)begin
			inElement =inData[n];
			if(inElement<=0) shifted=0;
			//>>: logical shift, >>>: arithmetic shift
			else shifted =(inElement+(1<<(shift-1)))>>>shift;
			//(inElement+(1<<(shift-1))) for rounding, then shift right
			if(shifted<0) clipped ={outWidth{1'b0}};
			else if(shifted>((1<<outWidth)-1)) clipped ={outWidth{1'b1}};
			else clipped =shifted[(outWidth-1):0];
			outData[n] =clipped;
		end
	end
endmodule

module requantSign#(
	parameter int number   =128, parameter int number1 =number-1,
	parameter int inWidth  =32, parameter int inWidth1 =inWidth-1,
	parameter int outWidth =12, parameter int outWidth1 =outWidth-1,
	parameter int shift    =10)(

	input wire logic signed[inWidth1:0]  inData[0:number1],
	output     logic signed[outWidth1:0] outData[0:number1]);

	integer n;
	logic signed[inWidth1:0] inElement;
	logic signed[inWidth1:0] shifted;

	localparam signed[outWidth1:0] outMax     ={1'b0,{outWidth1{1'b1}}};//Largest positive value: 0111...1
	localparam signed[outWidth1:0] outMin     ={1'b1,{outWidth1{1'b0}}};//Most negative value:   1000...0
	localparam signed[inWidth1:0]  roundValue =(shift>0)?({{(inWidth-1){1'b0}},1'b1}<<(shift-1)):{inWidth{1'b0}};

	function automatic signed[(inWidth-1):0] shiftRound;
	//automatic: absx gets fresh storage on every call
		input signed[(inWidth-1):0] x;
		logic signed[(inWidth-1):0] absx;
		begin
			if(shift==0) shiftRound =x;
			else if(shift<0) shiftRound =(x<<<(-shift));
			else begin
				if(x>=0) shiftRound =((x+roundValue)>>>shift);
				else begin
					absx =-x;
					shiftRound =-((absx+roundValue)>>>shift);
				end
			end
		end
	endfunction

	always_comb begin
		for(n =0;n<number;n =n+1)begin
			inElement =inData[n];
			shifted =shiftRound(inElement);
			if(shifted>$signed(outMax)) outData[n] =outMax;
			else if(shifted<$signed(outMin)) outData[n] =outMin;
			else outData[n] =shifted[(outWidth-1):0];
		end
	end
endmodule

module relu#(
	parameter int number=16, number1=number-1,
	parameter int width =20, width1=width-1)(

	input wire logic signed[width1:0] inData[0:number1],
	output     logic signed[width1:0] outData[0:number1]);

	integer n;
	always_comb begin
		for(n=0;n<number;n=n+1)begin
			if(inData[n][width1]) outData[n] ='0;
			else outData[n] =inData[n];
		end
	end
endmodule

module sign#(
	parameter number =5, number1=number-1,
	parameter width  =32, width1=width-1)(

	input  wire logic signed[width1:0] inData[0:number1],
	output      logic                  outBits[0:number1]);

	integer n;
	always_comb begin
		for(n=0; n<number; n=n+1)begin
			if(inData[n]>0) outBits[n] =1'b1;
			else            outBits[n] =1'b0;
		end
	end
endmodule

module argmax#(
	parameter int width=32, width1=width-1,
	parameter int number=10, number1=number-1)(

	input  wire logic signed[width1:0] inData[0:number1],
	output      logic [((number>1)?$clog2(number):1)-1:0] outIndex);

	localparam int indexWidth =(number>1)?$clog2(number):1;
	integer i;
	logic signed[width1:0] maxValue;

	always_comb begin
		maxValue =inData[0];
		outIndex ='0;
		for(i=1;i<number;i++)begin
			if(inData[i]>maxValue)begin//Keep the first index on ties
				maxValue =inData[i];
				outIndex =indexWidth'(i);
			end
		end
	end
endmodule

module argmaxPIP#(
	parameter int width=32, width1=width-1,
	parameter int number=10, number1=number-1)(

	input  wire logic clk, rst, inValid,
	input  wire logic signed[width1:0] inData[0:number1],
	output wire logic outValid,
	output wire logic [((number>1)?$clog2(number):1)-1:0] outIndex);

	localparam int indexWidth =(number>1)?$clog2(number):1, indexW1=indexWidth-1;
	localparam int stageCount =(number>1)?$clog2(number):0;

	logic       [stageCount:0] validPIP;
	logic signed[width1:0]     maxValue[0:stageCount][0:number1];
	logic       [indexW1:0]    maxIndex[0:stageCount][0:number1];

	assign outValid =validPIP[stageCount];
	assign outIndex =maxIndex[stageCount][0];
	/*
	always_comb begin
		outValid =validPIP[stageCount];
		outIndex =maxIndex[stageCount][0];
	end
	*/
	always_ff@(posedge clk)begin
		if(rst) validPIP <='0;
		else begin
			validPIP[0] <=inValid;
			for(int stage=1;stage<=stageCount;stage++)
				validPIP[stage] <=validPIP[stage-1];
		end
	end

	genvar lane, level, node;
	generate
		for(lane=0;lane<number;lane++)begin:inputLanes
			always_ff@(posedge clk)begin
				if(rst) {maxValue[0][lane],maxIndex[0][lane]} <='0;
				else if(inValid)begin
					maxValue[0][lane] <=inData[lane];
					maxIndex[0][lane] <=indexWidth'(lane);
				end
			end
		end
		for(level=1;level<=stageCount;level++)begin:stages
			localparam int previousCount =(number+(1<<(level-1))-1)>>(level-1);
			//previousCount =rounding(number/2^(level-1))
			localparam int nodeCount     =(previousCount+1)/2;
			for(node=0;node<nodeCount;node++)begin:nodes
				if((2*node+1)<previousCount)begin:compare
					always_ff@(posedge clk)begin
						if(rst) {maxValue[level][node],maxIndex[level][node]} <='0;
						else if(validPIP[level-1])begin
							if(maxValue[level-1][2*node+1]>maxValue[level-1][2*node])begin
								maxValue[level][node] <=maxValue[level-1][2*node+1];
								maxIndex[level][node] <=maxIndex[level-1][2*node+1];
							end
							else begin
								maxValue[level][node] <=maxValue[level-1][2*node];
								maxIndex[level][node] <=maxIndex[level-1][2*node];
							end
						end
					end
				end

				else begin:passThrough
					always_ff@(posedge clk)begin
						if(rst) {maxValue[level][node],maxIndex[level][node]} <='0;
						else if(validPIP[level-1])begin
							maxValue[level][node] <=maxValue[level-1][2*node];
							maxIndex[level][node] <=maxIndex[level-1][2*node];
						end
					end
				end
			end
		end
	endgenerate

	`ifndef SYNTHESIS
	initial begin
		if(width<1 || number<1) $fatal(1, "argmaxPIP requires width and number >=1");
	end
	`endif
endmodule