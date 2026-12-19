`timescale 1ns/1ps

//Fair random bit source for dropChannelMask: the RO-TRNG front end of ip/rng (top.v without the SNGs).
//  13 ring oscillators (RO.v, 3 LUT1 inverters each) -> 2-stage sampling -> XOR -> register
//randomBit changes every clock; randomValid is 1 after reset.
//Define RNG_SIMULATION to replace the ROs with xorshift32 (ROs are zero-delay loops in simulation).
//Constraints: RO nets need ALLOW_COMBINATORIAL_LOOPS, and the first sampling stage (sampleMeta) gets a false path.
module rngSource#(
	parameter int NRO  =13,//Number of ring oscillators
	parameter int NINV =3)(//Inverters per ring oscillator
	//##################################################
	input       logic clk, rst,

	output wire logic randomBit,
	output wire logic randomValid);
	//##################################################
	logic rawRegistered =1'b0;
	logic validRegistered =1'b0;

	assign randomBit   =rawRegistered;
	assign randomValid =validRegistered;

`ifdef RNG_SIMULATION
	//########################################
	//##       Simulation  (xorshift32)     ##
	//########################################
	logic [31:0] simState =32'h8f12c3a5;
	logic [31:0] nextState;

	always_comb begin
		nextState =simState^(simState<<13);
		nextState =nextState^(nextState>>17);
		nextState =nextState^(nextState<<5);
	end

	always_ff@(posedge clk)begin
		if(rst)begin
			simState <=32'h8f12c3a5;
			rawRegistered <=1'b0;
			validRegistered <=1'b0;
		end
		else begin
			simState <=nextState;
			rawRegistered <=simState[0];
			validRegistered <=1'b1;
		end
	end
`else
	//########################################
	//##        Ring  Oscillators           ##
	//########################################
	wire [(NRO-1):0] rawROout;

	for(genvar roIndex=0; roIndex<NRO; roIndex++)begin:GEN_RO
		(* keep_hierarchy="yes", dont_touch="true" *)
		RO#(.NINV(NINV)) uRO(.en(1'b1), .raw_ro(rawROout[roIndex]));
	end

	//########################################
	//##        Sampling  and  XOR          ##
	//########################################
	(* ASYNC_REG="TRUE" *) logic [(NRO-1):0] sampleMeta ='0;//Asynchronous RO outputs land here first
	(* ASYNC_REG="TRUE" *) logic [(NRO-1):0] sampleSync ='0;

	always_ff@(posedge clk)begin
		sampleMeta <=rawROout;
		sampleSync <=sampleMeta;
		if(rst)begin
			rawRegistered <=1'b0;
			validRegistered <=1'b0;
		end
		else begin
			rawRegistered <=^sampleSync;
			validRegistered <=1'b1;
		end
	end
`endif
endmodule
