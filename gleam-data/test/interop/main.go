// Optional development verifier, never called by the Gleam package or tests.
// Uses the same decoder dependency and reader choices as go-data/barcode.
package main

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"os"

	"github.com/makiuchi-d/gozxing"
	"github.com/makiuchi-d/gozxing/datamatrix"
	"github.com/makiuchi-d/gozxing/oned"
	"github.com/makiuchi-d/gozxing/qrcode"
)

type vector struct {
	Name, Format, Input string
	ExpectedHex         string `json:"expected_hex"`
	Extended            bool
	Rows                []string
	Codewords           []byte
}

func main() {
	if len(os.Args) != 2 {
		panic("usage: go run . ../fixtures/barcodes.json")
	}
	contents, err := os.ReadFile(os.Args[1])
	if err != nil {
		panic(err)
	}
	var vectors []vector
	if err = json.Unmarshal(contents, &vectors); err != nil {
		panic(err)
	}
	if len(vectors) == 0 {
		panic("empty fixture set")
	}
	formats := map[string]int{}
	for _, v := range vectors {
		if err := verify(v); err != nil {
			panic(fmt.Sprintf("%s: %v", v.Name, err))
		}
		formats[v.Format]++
	}
	fmt.Printf("%d vectors decoded and matched across %d formats\n", len(vectors), len(formats))
}

func verify(v vector) error {
	expected, err := hex.DecodeString(v.ExpectedHex)
	if err != nil {
		return err
	}
	if len(v.Rows) == 0 || len(v.Rows[0]) == 0 {
		return fmt.Errorf("empty module grid")
	}
	const scale, quiet = 4, 10
	height := len(v.Rows)
	if height == 1 {
		height = 50
	}
	img := image.NewGray(image.Rect(0, 0, (len(v.Rows[0])+2*quiet)*scale, (height+2*quiet)*scale))
	for i := range img.Pix {
		img.Pix[i] = 255
	}
	for y := 0; y < height; y++ {
		row := v.Rows[0]
		if len(v.Rows) > 1 {
			row = v.Rows[y]
		}
		if len(row) != len(v.Rows[0]) {
			return fmt.Errorf("ragged grid")
		}
		for x, pixel := range row {
			if pixel != '0' && pixel != '1' {
				return fmt.Errorf("invalid module")
			}
			if pixel == '1' {
				for dy := 0; dy < scale; dy++ {
					for dx := 0; dx < scale; dx++ {
						img.SetGray((x+quiet)*scale+dx, (y+quiet)*scale+dy, color.Gray{Y: 0})
					}
				}
			}
		}
	}
	bitmap, err := gozxing.NewBinaryBitmapFromImage(img)
	if err != nil {
		return err
	}
	var reader gozxing.Reader
	switch v.Format {
	case "CODE_39":
		reader = oned.NewCode39ReaderWithFlags(false, v.Extended)
	case "CODE_93":
		reader = oned.NewCode93Reader()
	case "CODE_128":
		reader = oned.NewCode128Reader()
	case "CODABAR":
		reader = oned.NewCodaBarReader()
	case "ITF":
		reader = oned.NewITFReader()
	case "EAN_8":
		reader = oned.NewEAN8Reader()
	case "EAN_13":
		reader = oned.NewEAN13Reader()
	case "UPC_A":
		reader = oned.NewUPCAReader()
	case "QR_CODE":
		reader = qrcode.NewQRCodeReader()
	case "DATA_MATRIX":
		reader = datamatrix.NewDataMatrixReader()
	default:
		return fmt.Errorf("unknown format %q", v.Format)
	}
	hints := map[gozxing.DecodeHintType]interface{}{
		gozxing.DecodeHintType_TRY_HARDER:               true,
		gozxing.DecodeHintType_RETURN_CODABAR_START_END: true,
	}
	decoded, err := reader.Decode(bitmap, hints)
	if err != nil {
		hints[gozxing.DecodeHintType_PURE_BARCODE] = true
		decoded, err = reader.Decode(bitmap, hints)
	}
	if err != nil {
		return err
	}
	if !bytes.Equal([]byte(decoded.GetText()), expected) {
		return fmt.Errorf("decoded bytes %x, expected %x", []byte(decoded.GetText()), expected)
	}
	if decoded.GetBarcodeFormat().String() != v.Format {
		return fmt.Errorf("wrong detected format")
	}
	if len(v.Codewords) > 0 {
		raw := decoded.GetRawBytes()
		if len(raw) < 2 || !bytes.Equal(raw[:len(raw)-2], v.Codewords) {
			return fmt.Errorf("decoded codewords %v, expected prefix %v", raw, v.Codewords)
		}
	}
	if v.Format == "DATA_MATRIX" {
		// Flip one data module without changing the finder border.
		for dy := 0; dy < scale; dy++ {
			for dx := 0; dx < scale; dx++ {
				x, y := (quiet+1)*scale+dx, (quiet+1)*scale+dy
				img.SetGray(x, y, color.Gray{Y: 255 - img.GrayAt(x, y).Y})
			}
		}
		bitmap, err = gozxing.NewBinaryBitmapFromImage(img)
		if err != nil {
			return err
		}
		hints[gozxing.DecodeHintType_PURE_BARCODE] = true
		corrected, err := reader.Decode(bitmap, hints)
		if err != nil {
			return fmt.Errorf("one-module correction failed: %w", err)
		}
		if !bytes.Equal([]byte(corrected.GetText()), expected) {
			return fmt.Errorf("wrong corrected payload")
		}
	}
	return nil
}
