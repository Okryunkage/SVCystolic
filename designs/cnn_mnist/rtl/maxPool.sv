`timescale 1ns/1ps
`default_nettype none

//Streaming max pooling: receive all channels at each pixel in row-major order.
//Buffer previous rows and column-wise maxima to compute each pooling window.
//Output complete windows aligned with stride; assert done on the last input pixel.
//Assert start before each feature-map tile. History needs no reset:
//incoming pixels overwrite it before the first valid output.

module maxPool#(
	parameter int channels =8, ch1 =channels-1,
	parameter int inHeight =28, inWidth =28,
	parameter int dataWidth =8, dW1 =dataWidth-1,
	parameter int kernelSize =2,
	parameter int stride =2,
	parameter int rowW =(inHeight>1)?$clog2(inHeight):1, rowW1 =rowW-1,
	parameter int colW =(inWidth>1) ?$clog2(inWidth) :1, colW1 =colW-1)(

	input wire logic         clk, rst, start, inValid,
	input wire logic [dW1:0] inData[0:ch1],
	output     logic         outValid,
	output     logic [dW1:0] outData[0:ch1],
	output     logic         done);

	logic[rowW1:0] rowIndex;
	logic[colW1:0] columnIndex;

	localparam int historySize =(kernelSize>1)?kernelSize-1:1, hs1 =historySize-1;
	logic[dW1:0] previousRow[0:ch1][0:hs1][0:(inWidth-1)];
	//Pixel history indexed by [channel][row history][column]
	//Index 0 holds the most recently stored row value at each column
	logic[dW1:0] leftVerticalMax[0:ch1][0:hs1];
	//Vertical maxima from previous columns, indexed by [channel][column history]
	//Index 0 holds the most recently stored vertical maximum

	integer channel;
	logic[dW1:0] verticalMax[0:ch1];
	//Combinational maximum of the current pixel and previous rows in its column
	logic[dW1:0] windowMax[0:ch1];
	wire windowValid =int'(rowIndex)>=kernelSize-1 &&
		int'(columnIndex)>=kernelSize-1 &&
		((int'(rowIndex)-(kernelSize-1))%stride)==0 &&
		((int'(columnIndex)-(kernelSize-1))%stride)==0;
		//Output a complete pooling window only when its top-left position aligns with stride.

	always_comb begin
		for(integer c=0;c<channels;c++)begin
			verticalMax[c] =inData[c];
			for(integer r=0;r<kernelSize-1;r++)begin
				if(previousRow[c][r][columnIndex]>verticalMax[c])
					verticalMax[c] =previousRow[c][r][columnIndex];
			end
			//For each channel, find the vertical maximum using the current pixel
			//and previous rows at the same column.
			windowMax[c] =verticalMax[c];
			for(integer x=0;x<kernelSize-1;x++)begin
				if(leftVerticalMax[c][x]>windowMax[c]) windowMax[c] =leftVerticalMax[c][x];
			end
			//Compare it with stored vertical maxima from the previous columns
			//to obtain the maximum over the entire pooling window.
		end
	end

	always_ff@(posedge clk)begin
		//Shift older history and store the current pixel and vertical maximum
		if(!rst && !start && inValid && kernelSize>1)begin
			for(integer c=0;c<channels;c++)begin
				previousRow[c][0][columnIndex] <=inData[c];
				for(integer r=1;r<kernelSize-1;r++)
					previousRow[c][r][columnIndex] <=previousRow[c][r-1][columnIndex];
				leftVerticalMax[c][0] <=verticalMax[c];
				for(integer x=1;x<kernelSize-1;x++)
					leftVerticalMax[c][x] <=leftVerticalMax[c][x-1];
			end
		end
	end

	always_ff@(posedge clk)begin
		if(rst)begin
			{rowIndex,columnIndex,outValid,done} <='0;
			for(channel=0;channel<channels;channel=channel+1)
				outData[channel] <='0;
		end
		else begin
			{outValid,done} <='0;
			if(start)begin
				{rowIndex,columnIndex} <='0;
			end
			else if(inValid)begin
				if(windowValid)begin
					for(channel=0;channel<channels;channel=channel+1)
						outData[channel] <=windowMax[channel];
					outValid <=1'b1;
				end
				if(columnIndex==inWidth-1)begin
					columnIndex <='0;
					if(rowIndex==inHeight-1)begin
						rowIndex <='0;
						done <=1'b1;
					end
					else rowIndex <=rowIndex+1'b1;
				end
				else columnIndex <=columnIndex+1'b1;
			end
		end
	end

	`ifndef SYNTHESIS
	initial begin
		if(kernelSize<1 || inHeight<kernelSize || inWidth<kernelSize)
			$fatal(1, "maxPool requires 1 <= kernelSize <= min(inHeight,inWidth)");
		if(stride<1) $fatal(1, "maxPool requires stride >=1");
		if(channels<1 || dataWidth<1) $fatal(1, "maxPool requires channels and dataWidth >=1");
	end
	`endif
endmodule
`default_nettype wire