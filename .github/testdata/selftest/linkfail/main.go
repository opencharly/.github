package main

import _ "unsafe"

//go:linkname missing example.com/nowhere.Missing
func missing()

func main() { missing() }
