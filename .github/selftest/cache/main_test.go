package main

import (
	"os"
	"strings"
	"testing"
)

func TestExternalInput(t *testing.T) {
	b, err := os.ReadFile("input.txt")
	if err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(b)) != "ok" {
		t.Fatalf("input.txt is %q", strings.TrimSpace(string(b)))
	}
}
