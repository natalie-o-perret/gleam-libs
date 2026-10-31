package main

import (
	"encoding/json"
	"os"
	"testing"
)

func TestRetainedVectors(t *testing.T) {
	contents, err := os.ReadFile("../fixtures/barcodes.json")
	if err != nil {
		t.Fatal(err)
	}
	var vectors []vector
	if err := json.Unmarshal(contents, &vectors); err != nil {
		t.Fatal(err)
	}
	if len(vectors) == 0 {
		t.Fatal("empty fixture set")
	}
	for _, v := range vectors {
		t.Run(v.Name, func(t *testing.T) {
			if err := verify(v); err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestMalformedVectors(t *testing.T) {
	for _, v := range []vector{
		{ExpectedHex: "bad hex"},
		{ExpectedHex: "", Rows: nil},
		{Rows: []string{"11", "1"}},
		{Rows: []string{"1x"}},
		{Format: "UNKNOWN", Rows: []string{"111"}},
	} {
		if err := verify(v); err == nil {
			t.Fatalf("accepted malformed vector: %#v", v)
		}
	}
}
