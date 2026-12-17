// Vivado/simulator source list for the systolic-array CNN, paths relative to the repository root.
// Every file is inside designs/cnn_mnist_systolic (copies; nothing is shared with designs/cnn_mnist).
// Load in Vivado with: source scripts/vivadoAddSources.tcl; addSources designs/cnn_mnist_systolic/files.f
// Top module: cnnTop. rngSource (used by dropChannelMask) is not in the repository yet.
// rtl/cial/ holds the proposed arithmetic blocks copied from ip/systolic/rtlREV/elem.
designs/cnn_mnist_systolic/rtl/UART.sv
designs/cnn_mnist_systolic/rtl/cialEEngine.sv
designs/cnn_mnist_systolic/rtl/cnnAccel.sv
designs/cnn_mnist_systolic/rtl/cnnTop.sv
designs/cnn_mnist_systolic/rtl/convLayer.sv
designs/cnn_mnist_systolic/rtl/convWindow.sv
designs/cnn_mnist_systolic/rtl/dropChannelMask.sv
designs/cnn_mnist_systolic/rtl/fcInputReader.sv
designs/cnn_mnist_systolic/rtl/fcLayer.sv
designs/cnn_mnist_systolic/rtl/functions.sv
designs/cnn_mnist_systolic/rtl/maxPool.sv
designs/cnn_mnist_systolic/rtl/mcAggregator.sv
designs/cnn_mnist_systolic/rtl/mnistImageMEM.sv
designs/cnn_mnist_systolic/rtl/paramMEM.sv
designs/cnn_mnist_systolic/rtl/cial/adder.v
designs/cnn_mnist_systolic/rtl/cial/bka.v
designs/cnn_mnist_systolic/rtl/cial/multiplier.v
designs/cnn_mnist_systolic/rtl/cial/tree.v
designs/cnn_mnist_systolic/rtl/rng/RO.v
designs/cnn_mnist_systolic/rtl/rng/controller.v
designs/cnn_mnist_systolic/rtl/rng/sng.v
designs/cnn_mnist_systolic/rtl/rng/sng_lut.v
designs/cnn_mnist_systolic/rtl/rng/sng_mux.v
designs/cnn_mnist_systolic/rtl/rng/top.v
