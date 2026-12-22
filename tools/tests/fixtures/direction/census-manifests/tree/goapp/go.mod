module example.invalid/goapp

go 1.25

toolchain go1.27.5

require (
	example.invalid/golib v0.0.0
	golang.org/x/text v0.21.0 // indirect
)

replace example.invalid/golib => ../golib
