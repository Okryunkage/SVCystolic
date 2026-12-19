`timescale 1ns/1ps

//Board-level check: drive cnnTop through its UART pin exactly as tools/host.py does on the PC.
//REQUEST_FILE : request frames from host.py (one hex byte per line, 789 bytes per frame)
//REPLY_FILE   : every byte cnnTop sends back (one hex byte per line), decoded by check.py
//Reply length per frame: 46 bytes (command 03) or 50 x 50 bytes (command 04).
module tb_cnnTop#(
	parameter     PARAM_DIR    ="data",
	parameter     REQUEST_FILE ="request.hex",
	parameter     REPLY_FILE   ="reply.hex",
	parameter int FRAMES       =1);
	//##################################################
	localparam real bitTime   =125.0;//8 Mbaud
	localparam int  frameSize =789;

	logic clk=0, resetN=0, uartRX=1;
	wire  uartTX;
	wire  [7:0] led;
	always #5 clk=~clk;

	cnnTop#(.parameterDir(PARAM_DIR)) dut(
		.clk(clk), .resetN(resetN), .uartRX(uartRX), .uartTX(uartTX), .led(led));

	logic [7:0] request[0:(FRAMES*frameSize-1)];
	int         replyFile;

	task automatic sendByte(input logic[7:0] value);
		uartRX =0; #(bitTime);
		for(int b=0; b<8; b++)begin uartRX =value[b]; #(bitTime); end
		uartRX =1; #(bitTime);
	endtask

	task automatic receiveByte(output logic[7:0] value);
		@(negedge uartTX);
		#(bitTime*1.5);
		for(int b=0; b<8; b++)begin value[b] =uartTX; #(bitTime); end
		if(uartTX!==1'b1) $fatal(1,"stop bit missing");
	endtask

	initial begin
		logic [7:0] value;
		int expected;
		$readmemh(REQUEST_FILE, request);
		replyFile =$fopen(REPLY_FILE, "w");
		#100 resetN =1;
		#1000;
		for(int f=0; f<FRAMES; f++)begin
			expected =(request[f*frameSize+2]==8'h04)?50*50:46;
			fork
				for(int i=0; i<frameSize; i++) sendByte(request[f*frameSize+i]);
				for(int i=0; i<expected; i++)begin
					receiveByte(value);
					$fdisplay(replyFile, "%02x", value);
				end
			join
			$display("frame %0d: command %02x, %0d reply bytes, led=%b", f, request[f*frameSize+2], expected, led);
			#2000;
		end
		$fclose(replyFile);
		$finish;
	end

	initial begin
		#(200_000_000);
		$fatal(1,"timeout");
	end
endmodule
