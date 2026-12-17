// Vivado/simulator source list for this design, paths relative to the repository root.
// Load in Vivado with: source scripts/vivadoAddSources.tcl; addSources designs/cnn_mnist/files.f
// rngSource (used by dropChannelMask) is not in the repository yet.
+incdir+common/include
designs/cnn_mnist/rtl/UART.sv
designs/cnn_mnist/rtl/convCore.sv
designs/cnn_mnist/rtl/convCoreSA.sv
designs/cnn_mnist/rtl/convInputReader.sv
designs/cnn_mnist/rtl/dropChannelMask.sv
designs/cnn_mnist/rtl/fcCore.sv
designs/cnn_mnist/rtl/fcInputReader.sv
designs/cnn_mnist/rtl/functions.sv
designs/cnn_mnist/rtl/maxPool.sv
designs/cnn_mnist/rtl/mcAggregator.sv
designs/cnn_mnist/rtl/mnistBRAMTOP.sv
designs/cnn_mnist/rtl/mnistImageMEM.sv
designs/cnn_mnist/rtl/paramMEM.sv
designs/cnn_mnist/rtl/systolicArray.sv
designs/cnn_mnist/rtl/topTOP.sv
designs/cnn_mnist/rtl/windowGenerator.sv
// RNG blocks (previously copied into rtl/rng)
ip/rng/rtl/RO.v
ip/rng/rtl/controller.v
ip/rng/rtl/sng.v
ip/rng/rtl/sng_lut.v
ip/rng/rtl/sng_mux.v
ip/rng/rtl/top.v
