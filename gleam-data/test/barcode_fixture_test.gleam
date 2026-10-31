import barcode_fixture_writer
import gleeunit/should

pub fn independently_decoded_symbols_regression_test() {
  let assert Ok(expected) = barcode_fixture_writer.read_fixture()
  barcode_fixture_writer.render() |> should.equal(Ok(expected))
}
