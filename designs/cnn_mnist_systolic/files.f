// Vivado/simulator source list for the systolic-array CNN, paths relative to the repository root.
// Every file is inside designs/cnn_mnist_systolic (copies; nothing is shared with designs/cnn_mnist).
// Load in Vivado with: source scripts/vivadoAddSources.tcl; addSources designs/cnn_mnist_systolic/files.f
// Top module: topTOPSA. rngSource (used by dropChannelMask) is not in the repository yet.
// convCore.sv, convInputReader.sv and fcCore.sv stay in rtl/ for the comparison testbenches only.
designs/cnn_mnist_systolic/rtl/UART.sv
designs/cnn_mnist_systolic/rtl/convCoreSA.sv
designs/cnn_mnist_systolic/rtl/dropChannelMask.sv
designs/cnn_mnist_systolic/rtl/fcCoreSA.sv
designs/cnn_mnist_systolic/rtl/fcInputReader.sv
designs/cnn_mnist_systolic/rtl/functions.sv
designs/cnn_mnist_systolic/rtl/maxPool.sv
designs/cnn_mnist_systolic/rtl/mcAggregator.sv
designs/cnn_mnist_systolic/rtl/mnistBRAMTOPSA.sv
designs/cnn_mnist_systolic/rtl/mnistImageMEM.sv
designs/cnn_mnist_systolic/rtl/paramMEM.sv
designs/cnn_mnist_systolic/rtl/systolicArray.sv
designs/cnn_mnist_systolic/rtl/topTOPSA.sv
designs/cnn_mnist_systolic/rtl/windowGenerator.sv
designs/cnn_mnist_systolic/rtl/rng/RO.v
designs/cnn_mnist_systolic/rtl/rng/controller.v
designs/cnn_mnist_systolic/rtl/rng/sng.v
designs/cnn_mnist_systolic/rtl/rng/sng_lut.v
designs/cnn_mnist_systolic/rtl/rng/sng_mux.v
designs/cnn_mnist_systolic/rtl/rng/top.v
