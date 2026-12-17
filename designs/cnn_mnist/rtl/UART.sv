`timescale 1ns/1ps

module UART#(
	parameter int clkHz=100_000_000,
	parameter int baud =115_200)(

	input       logic      clk, rst, rx,
	output wire logic      tx,
	output      logic[7:0] rxData,
	output      logic      rxValid, rxError,
	input       logic      txStart,
	input       logic[7:0] txData,
	output      logic      txBusy, txDone);

	//Compute the greatest common divisor (GCD) at elaboration time.
	//Reduce the clock/baud ratio to minimize phase accumulator width.
	function automatic integer gcd(input integer a, b);
	//automatic gives each call its own argument and local variable storage.
		integer remainder;
		while(b!=0)begin
			remainder =a%b;
			a =b;
			b =remainder;
		end
		return a;
	endfunction
	localparam int               divisor   =gcd(clkHz,baud);
	localparam int               clkUnit   =2*(clkHz/divisor);
	localparam int               baudUnit  =2*(baud/divisor);
	localparam int               phaseW    =$clog2(clkUnit); localparam int phaseW1 =phaseW-1;
	localparam logic[phaseW1:0] threshold =phaseW'(clkUnit-baudUnit);
	//Add baudUnit each clock; advance one UART bit when the sum reaches clkUnit.
	//Check "phase>=clkUnit-baudUnit" to detect this before addition.
	//On a bit tick, retain the remainder: phase+baudUnit-clkUnit.
	//At [100MHz / 8Mbps], this alternates 13/12-clock intervals (12.5 on average).

	(*ASYNC_REG="TRUE"*) logic rxMeta =1'b1, rxSync =1'b1; //Sync Reg for rx

	typedef enum logic[1:0] {RX_IDLE,RX_START,RX_DATA,RX_STOP} rxStateType;
	rxStateType rxState;

	logic[phaseW1:0] rxPhase, txPhase;
	wire             rxTick =rxPhase >=threshold;
	wire             txTick =txPhase >=threshold;

	//rx only receive 8bit data, while tx transmit data with start&stop sign.
	//This makes txShift 10bit & 4bit txIndex.
	logic[2:0] rxIndex;
	logic[3:0] txIndex;
	logic[7:0] rxShift;
	logic[9:0] txShift;

	assign tx =txBusy?txShift[0]:1'b1;
	always_ff@(posedge clk) {rxSync,rxMeta} <={rxMeta,rx};

	always_ff@(posedge clk)begin
		if(rst)begin
			rxState <=RX_IDLE;
			{rxPhase,rxIndex,rxShift,rxData,rxValid,rxError} <='0;
		end
		else begin
			{rxValid,rxError} <='0;
			case(rxState)
				RX_IDLE:
					if(!rxSync)begin
						rxPhase <=phaseW'(clkUnit/2);
						rxState <=RX_START;
					end
				RX_START:
					if(!rxTick)     rxPhase <=rxPhase+phaseW'(baudUnit);
					else if(rxSync) rxState <=RX_IDLE;
					else begin
						rxIndex <=0;
						rxPhase <=rxPhase-threshold;
						rxState <=RX_DATA;
					end
				RX_DATA:
					if(!rxTick) rxPhase <=rxPhase+phaseW'(baudUnit);
					else begin
						rxShift[rxIndex] <=rxSync;
						rxPhase <=rxPhase-threshold;
						if(rxIndex==7) rxState <=RX_STOP;
						else rxIndex <=rxIndex+1'b1;
					end
				RX_STOP:
					if(!rxTick) rxPhase <=rxPhase+phaseW'(baudUnit);
					else begin
						rxData <=rxShift;
						rxValid <=rxSync;
						rxError <=!rxSync;
						rxState <=RX_IDLE;
					end
			endcase
		end
	end

	always_ff@(posedge clk)begin
		if(rst)begin
			{txBusy,txDone,txPhase,txIndex} <='0;
			txShift <='1;
		end
		else begin
			txDone <=0;
			if(!txBusy)begin
				if(txStart)begin
					txShift <={1'b1,txData,1'b0};
					{txPhase,txIndex} <='0;
					txBusy <=1;
				end
			end
			else if(!txTick) txPhase <=txPhase+phaseW'(baudUnit);
			else if(txIndex==9)begin
				{txBusy,txDone} <=2'b01;
			end
			else begin
				txShift <={1'b1,txShift[9:1]};
				txIndex <=txIndex+1'b1;
				txPhase <=txPhase-threshold;
			end
		end
	end
	`ifndef SYNTHESIS
	initial if(baud<1 || clkHz<1 || clkHz/baud<8) $fatal(1,"Invalid clock/baud");
	`endif
endmodule