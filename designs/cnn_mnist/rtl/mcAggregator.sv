`timescale 1ns/1ps

module mcAggregator#(
	parameter int classes     =10,
	parameter int iterations  =50,
	parameter int scoreW      =32,
	parameter int scoreFrac   =11,
	parameter int expStepFrac =5,
	parameter int expDepth    =512,
	parameter int probW       =16,
	parameter int entIdxW     =12,
	parameter int entW        =16,
	parameter     expFile     ="mc"
)