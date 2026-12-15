#!/bin/bash
# Run with the same Linux dependencies as COG2GRD.sh.
set -eu

converter=$(cd "$(dirname "$0")/.." && pwd)/COG2GRD.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"

if bash "$converter" >usage.log 2>&1; then
	echo "Expected missing arguments to fail" >&2
	exit 1
fi
grep -q '#usage:' usage.log

product=S1A_IW_GRDH_1SDV_20250518T064730_20250518T064754_059245_075A15
safe_dir="${product}_9505_COG.SAFE"
mkdir -p "$safe_dir/annotation" "$safe_dir/measurement" "input files" "output files"

# Build a small uncompressed TIFF with one strip per row and no trailing metadata.
# Sentinel-1 COGs carry the original TIFF header and footer as appended gzip streams.
gdal_create -q -of GTiff -ot UInt16 -outsize 4096 8 -burn 42 reference.tiff
header_bytes=$(( $(wc -c < reference.tiff) - 4096 * 8 * 2 ))
head -c "$header_bytes" reference.tiff | gzip -c > header.gz
gzip -c < /dev/null > footer.gz
cog="$safe_dir/measurement/product-cog.tiff"
gdal_translate -q -of COG -mo "GRD_ORIGINAL_HEADER_SIZE=$(wc -c < header.gz)" \
	-mo "GRD_ORIGINAL_FOOTER_SIZE=$(wc -c < footer.gz)" reference.tiff "$cog"
cat footer.gz header.gz >> "$cog"

cat > "$safe_dir/manifest.safe" <<'XML'
<xfdu:XFDU xmlns:xfdu="urn:ccsds:schema:xfdu:1" xmlns:safe="http://www.esa.int/safe/sentinel-1.0">
  <metadataSection><metadataObject ID="processing"><metadataWrap><xmlData>
    <safe:processing name="COG Conversion"><safe:resource><safe:processing name="SLC Processing"/></safe:resource></safe:processing>
  </xmlData></metadataWrap></metadataObject></metadataSection>
</xfdu:XFDU>
XML
echo '<annotation/>' > "$safe_dir/annotation/product-cog.xml"
zip -qr "input files/${product}_9505_COG.zip" "$safe_dir"
cp "input files/${product}_9505_COG.zip" "input files/$safe_dir.zip"

bash "$converter" -i "input files/${product}_9505_COG.zip"
bash "$converter" -i "input files/$safe_dir.zip" -o "output files"

set -- "input files/${product}_"????.zip
test "$#" -eq 1
grd_zip=${1##*/}
grd_dir="${grd_zip%.zip}.SAFE"
for output in "input files/$grd_zip" "output files/$grd_zip"; do
	unzip -tq "$output"
	unzip -p "$output" "$grd_dir/measurement/product.tiff" > restored.tiff
	cmp reference.tiff restored.tiff
	unzip -p "$output" "$grd_dir/annotation/product.xml" | grep -q '<annotation/>'
	unzip -p "$output" "$grd_dir/manifest.safe" > manifest.safe
	test "${product}_$(jacksum -a 'crc:16,1021,FFFF,false,false,0' -X -F '#CHECKSUM' manifest.safe).zip" = "$grd_zip"
done
cmp "input files/${product}_9505_COG.zip" "input files/$safe_dir.zip"
echo 'COG2GRD archive checks passed'
