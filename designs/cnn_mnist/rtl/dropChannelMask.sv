`timescale 1ns/1ps

//Build per-channel MC-dropout masks: rngSource -> SNG (sng_lut or sng_mux) -> mask bits.
//rngSource gives one fair random bit per clock (13 ROs, 2-stage sync, XOR).
//Define RNG_SIMULATION to replace the ROs with an xorshift model in simulation.
//Each SNG output uses its own non-overlapping 4-bit sample, so channel decisions are independent.
//Drop probability = dropProb/16:
//  modelSel=0 -> sng_lut (threshold LUT),  modelSel=1 -> sng_mux (MUX chain)
module dropChannelMask#(
	parameter int channels1 =32, channels2 =64,
	parameter int dropProb1 =2,//Layer 1 drop probability = 2/16
	parameter int dropProb2 =3)(//Layer 2 drop probability = 3/16
	//##################################################
	input       logic                     clk, rst, start,
	input       logic                     modelSel,//0: LUT, 1: MUX. Latched at start.

	output      logic                     busy, done,
	output      logic [(channels1-1):0]   mask1,
	output      logic [(channels2-1):0]   mask2);
	//##################################################
	localparam int indexWidth =(channels1+channels2>1)?$clog2(channels1+channels2):1;

	//########################################
	//##         Progress  Counters         ##
	//########################################
	logic        [(indexWidth-1):0]  index;//Channel being decided: 0..channels1-1 -> mask1, channels1.. -> mask2
	logic                            modelLatched;//modelSel captured at start, fixed for the whole run
	logic                            primed;//First SNG output after start is discarded (it may use the previous run's layer)

	//########################################
	//##          Random Bit Source         ##
	//########################################
	wire                             rawBit;//One fair random bit per clock
	wire                             rawValid;//Unused: SNGs consume a bit every clock

	rngSource rng(
		.clk(clk), .rst(rst),
		.randomBit(rawBit), .randomValid(rawValid));

	//########################################
	//##             SNG  Units             ##
	//########################################
	wire                             layer2 =!(index<channels1);//Current channel belongs to layer 2
	wire                             lutBit, lutValid;//sng_lut output: 1 = drop
	wire                             muxBit, muxValid;//sng_mux output: 1 = drop
	wire                             dropBit  =modelLatched?muxBit  :lutBit;
	wire                             dropValid=modelLatched?muxValid:lutValid;

	sng_lut#(
		.prob0(dropProb1), .prob1(dropProb2),
		.prob2(dropProb1), .prob3(dropProb2)) lutSng(
		.clk(clk), .rst(rst),
		.rawBit(rawBit), .probSel({1'b0,layer2}),
		.randomBit(lutBit), .randomValid(lutValid));

	sng_mux muxSng(
		.clk(clk), .rst(rst),
		.rawBit(rawBit), .probability(layer2?4'(dropProb2):4'(dropProb1)),
		.randomBit(muxBit), .randomValid(muxValid));

	//##################################################
	always_ff@(posedge clk)begin
		if(rst)begin
			busy <=0;
			done <=0;
			index <='0;
			modelLatched <=0;
			primed <=0;
			mask1 <='1;
			mask2 <='1;
		end
		else begin
			done <=0;
			if(start && !busy)begin
				busy <=1;
				index <='0;
				modelLatched <=modelSel;
				primed <=0;
				mask1 <='1;
				mask2 <='1;
			end
			else if(busy && dropValid)begin
				if(!primed) primed <=1;//Discard: this bit may have been generated before index was reset
				else begin
					if(index<channels1) mask1[index] <=!dropBit;//1 = keep, 0 = drop
					else mask2[index-channels1] <=!dropBit;
					if(index==channels1+channels2-1)begin
						busy <=0;
						done <=1;
					end
					else index <=index+1'b1;
				end
			end
		end
	end

	//##################################################
	`ifndef SYNTHESIS
	initial begin
		if(channels1<1 || channels2<1) $fatal(1,"Mask channel counts must be positive");
		if(dropProb1<0 || dropProb1>15 || dropProb2<0 || dropProb2>15)
			$fatal(1,"dropProb must be 0..15 (shared by sng_lut and the 4-bit sng_mux input)");
	end
	`endif
endmodule