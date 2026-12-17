`timescale 1ns/1ps

//Weight-stationary systolic array: rows x cols PEs.
//  row    r : one kernel position (kernelRow*kernelW + kernelCol); its input enters at the left edge.
//  column c : one output channel of the current tile; its partial sum leaves at the bottom edge.
//Inputs move right one PE per clock, partial sums move down one PE per clock, weights stay in place.
//
//Timing (latency =rows+cols-1):
//  inData[0:rows-1] presented together in clock T (one conv pixel, all kernel positions)
//  -> row r is delayed r clocks (input skew) so it meets the partial sum coming down from row r-1
//  -> column c leaves the bottom at T+rows+c, then waits cols-1-c clocks (output deskew)
//  -> outData[0:cols-1] for that pixel appears together in clock T+rows+cols-1, with outValid.
//A new pixel can enter every clock. Weights must not change while a pixel is inside the array.
module systolicPE#(
	parameter int dataWidth=8, wWidth=8, psumWidth=21,
	parameter bit inSigned=1'b0)(
	//##################################################
	input       logic                         clk, rst,
	input       logic                         weightLoad,//Capture weightIn into the stationary weight register
	input       logic signed [(wWidth-1):0]   weightIn,

	input       logic        [(dataWidth-1):0] inLeft,//Input from the left neighbour (or the skewed left edge)
	input       logic signed [(psumWidth-1):0] psumUp,//Partial sum from the PE above (0 at the top row)

	output      logic        [(dataWidth-1):0] inRight,//Registered copy of inLeft for the right neighbour
	output      logic signed [(psumWidth-1):0] psumDown);//psumUp + inLeft*weight, registered
	//##################################################
	localparam int productWidth =dataWidth+1+wWidth;//inLeft extended by 1 bit to signed, times weight

	logic signed [(wWidth-1):0]       weight;//Stationary weight, loaded once per pass
	logic signed [dataWidth:0]        inputValue;//inLeft extended by 1bit to signed
	logic signed [(productWidth-1):0] product;

	function automatic logic signed[dataWidth:0] extendInput(input logic[(dataWidth-1):0] value);
		if(inSigned) extendInput ={value[dataWidth-1], value};
		else         extendInput ={1'b0, value};
	endfunction

	always_comb begin
		inputValue =extendInput(inLeft);
		product    =inputValue*weight;
	end

	always_ff@(posedge clk)begin
		if(rst)             weight <='0;
		else if(weightLoad) weight <=weightIn;
	end

	//Data registers carry no reset: a pixel's partial sum is rebuilt from row 0, so stale
	//contents never reach a valid output (validity is tracked in systolicArray).
	always_ff@(posedge clk)begin
		inRight  <=inLeft;
		psumDown <=psumUp+psumWidth'(product);
	end
endmodule

module systolicArray#(
	parameter int rows=9, cols=8,
	parameter int dataWidth=8, wWidth=8,
	parameter bit inSigned=1'b0,
	parameter int psumWidth =dataWidth+1+wWidth+((rows>1)?$clog2(rows):0)+1,
	localparam int rowIdxW  =(rows>1)?$clog2(rows):1,
	localparam int latency  =rows+cols-1)(
	//##################################################
	input       logic                                   clk, rst,

	input       logic                                   weightLoad,//Load one row of weights this clock
	input       logic [(rowIdxW-1):0]                   weightRow,//Row (kernel position) being loaded
	input       logic signed [(cols-1):0][(wWidth-1):0] weightData,//One weight per column, same packing as paramMEM

	input       logic                                   inValid,
	input       logic [(dataWidth-1):0]                 inData[0:(rows-1)],//One value per row, all for the same pixel

	output wire logic                                   outValid,
	output wire logic signed [(psumWidth-1):0]          outData[0:(cols-1)]);//Column sums for the pixel that entered latency clocks ago
	//##################################################

	//########################################
	//##         PE interconnection         ##
	//########################################
	wire         [(dataWidth-1):0]   rowInput[0:(rows-1)];//Skewed left-edge input of each row
	wire         [(dataWidth-1):0]   horizontal[0:(rows-1)][0:cols];//[r][c]: input entering PE(r,c); [r][cols] is unused
	wire signed  [(psumWidth-1):0]   vertical[0:rows][0:(cols-1)];//[r][c]: partial sum entering PE(r,c); [rows][c] leaves the array

	//########################################
	//##          Valid  Tracking           ##
	//########################################
	logic        [(latency-1):0]     validPIP;//inValid delayed by the array latency

	assign outValid =validPIP[latency-1] && !rst;

	always_ff@(posedge clk)begin
		if(rst) validPIP <='0;
		else    validPIP <={validPIP[(latency-2):0],inValid};
	end

	//########################################
	//##            Input  Skew             ##
	//########################################
	//Row r passes through r registers, so row r sees a pixel r clocks after row 0.
	for(genvar r=0; r<rows; r=r+1)begin:INPUT_SKEW
		if(r==0)begin:direct
			assign rowInput[r] =inData[r];
		end
		else begin:delayed
			logic[(dataWidth-1):0] skew[0:(r-1)];
			always_ff@(posedge clk)begin//No reset: validity travels in validPIP
				skew[0] <=inData[r];
				for(int s=1; s<r; s++) skew[s] <=skew[s-1];
			end
			assign rowInput[r] =skew[r-1];
		end
	end

	//########################################
	//##              PE  Grid              ##
	//########################################
	for(genvar c=0; c<cols; c=c+1)begin:TOP_EDGE
		assign vertical[0][c] ='0;
	end

	for(genvar r=0; r<rows; r=r+1)begin:ROW
		assign horizontal[r][0] =rowInput[r];
		for(genvar c=0; c<cols; c=c+1)begin:COLUMN
			systolicPE#(
				.dataWidth(dataWidth), .wWidth(wWidth), .psumWidth(psumWidth),
				.inSigned(inSigned))
				pe(
				.clk(clk), .rst(rst),
				.weightLoad(weightLoad && (weightRow==rowIdxW'(r))), .weightIn(weightData[c]),
				.inLeft(horizontal[r][c]), .psumUp(vertical[r][c]),
				.inRight(horizontal[r][c+1]), .psumDown(vertical[r+1][c]));
		end
	end

	//########################################
	//##           Output  Deskew           ##
	//########################################
	//Column c leaves the bottom c clocks after column 0; delay it cols-1-c clocks to realign.
	for(genvar c=0; c<cols; c=c+1)begin:OUTPUT_DESKEW
		if(c==(cols-1))begin:direct
			assign outData[c] =vertical[rows][c];
		end
		else begin:delayed
			localparam int depth =cols-1-c;
			logic signed[(psumWidth-1):0] deskew[0:(depth-1)];
			always_ff@(posedge clk)begin//No reset: validity travels in validPIP
				deskew[0] <=vertical[rows][c];
				for(int s=1; s<depth; s++) deskew[s] <=deskew[s-1];
			end
			assign outData[c] =deskew[depth-1];
		end
	end

	//##################################################
	`ifndef SYNTHESIS
	initial begin
		if(rows<1 || cols<1 || latency<2)
			$fatal(1,"systolicArray requires rows>=1, cols>=1 and rows+cols>=3");
		if(psumWidth<dataWidth+1+wWidth+$clog2(rows))
			$fatal(1,"systolicArray psumWidth too small for rows products");
	end
	`endif
endmodule
