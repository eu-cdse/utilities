#!/bin/bash
#example of usage: COG2GRD.sh -i '/tmp/S1A_IW_GRDH_1SDV_20230206T165050_20230206T165115_047118_05A716_2626_COG.zip' -o /tmp
#developed by CloudFerro 
#contact jmusial@cloudferro.com
###############################
#release notes:
#Version 1.00 [20230602] - initial release
set -e
version="1.00"
usage()
{
cat << EOF
#usage: $0 options
This utility converts compressed (zipped) Sentinel-1 GRD .SAFE product in .COG format (cloud optimized geotiff) into compressed (zipped) GRD .SAFE product in .tiff.
Warning GDAL version >= 3.6 is required.
OPTIONS:
   -h      this message
   -i      input archive ending in _COG.zip or _COG.SAFE.zip
   -o      output directory (defaults to the input archive directory)
   -v      version

EOF
}
COG_zip=
out_dir=
while getopts "hi:o:v" OPTION; do
	case $OPTION in
		h)
			usage
			exit 0
			;;
		i)
			COG_zip=$OPTARG
			;;
		o)  
			out_dir=$OPTARG  
			;;
		v)
			echo GRD_decogifier version $version
			exit 0
			;;
		?)
			usage
			exit 1
			;;
	esac
done

if [ -z "$COG_zip" ]; then
	usage >&2
	exit 1
fi
case "$COG_zip" in
	*_COG.zip|*_COG.SAFE.zip) ;;
	*) echo "ERROR: $COG_zip does not appear to be a valid GRD COG file." >&2; exit 1 ;;
esac

command -v jacksum >/dev/null || { echo "ERROR: jacksum utility not installed. Please visit https://jacksum.net." >&2; exit 1; }
command -v xmlstarlet >/dev/null || { echo "ERROR: xmlstarlet utility not installed. Please type in cmd: sudo apt install xmlstarlet" >&2; exit 1; }
command -v gdal_translate >/dev/null || { echo "ERROR: GDAL library not installed. Please type in cmd: sudo apt install gdal-bin" >&2; exit 1; }

# Resolve paths before changing directory so relative -i and -o work independently.
if [[ $COG_zip != /* ]]; then
	COG_zip="$PWD/$COG_zip"
fi
out_dir=$(CDPATH= cd -- "${out_dir:-$(dirname "$COG_zip")}" && pwd -P)
work_dir=$(mktemp -d "$out_dir/.cog2grd.XXXXXXXX")
trap 'rm -rf -- "$work_dir"' EXIT
cd -- "$work_dir"
unzip "$COG_zip"

archive_name=${COG_zip##*/}
product_name=${archive_name%.zip}
product_name=${product_name%.SAFE}
safe_dir="${product_name}.SAFE"
if [ ! -f "$safe_dir/manifest.safe" ]; then
	echo "ERROR: archive is missing $safe_dir/manifest.safe" >&2
	exit 1
fi
cd -- "./$safe_dir"
output_manifest=manifest.safe
input_cogs=$(find . -name "*.tiff")
for input_cog in $input_cogs; do
	output_tmp=${input_cog%-*}'.tmp'
	output_tiff=${input_cog%-*}'.tiff' 
	read -r original_footer_size original_header_size <<< "$(gdalinfo -nogcp $input_cog | grep 'GRD_ORIGINAL_FOOTER\|GRD_ORIGINAL_HEADER' | cut -f 2 -d '=' | tr '\n' ' ')"
	gdal_translate -of GTIFF -co NUM_THREADS=ALL_CPUS $input_cog $output_tmp
	tiff_IFD_offset=$(od -An -j 4 -N 4 -i $output_tmp | tr -d ' ')
	tiff_ntags=$(od -An -j $tiff_IFD_offset -N 2 -i $output_tmp | tr -d ' ')
	read -r tag_size tag_offset <<< "$(seq 0 $tiff_ntags | head -n -1 | xargs -I {} bash -c "echo \$(od -An -j \$(echo '$tiff_IFD_offset + 2 + {} * 12'  | bc ) -N 2 -i $output_tmp) \$(od -An -j \$(echo '$tiff_IFD_offset + 2 + 4 + {} * 12'  | bc ) -N 4 -i $output_tmp) \$(od -An -j \$(echo '$tiff_IFD_offset+2+8+{}*12' | bc) -N 4 -l $output_tmp)" | grep 273 | cut -f 2- -d ' ')"
	read -r strip_start strip_end <<< "$(od -An -j $tag_offset -N $(echo "${tag_size}*4"| bc) -t u4 -w4 $output_tmp  | sed -e 1b -e '$!d' | tr -d ' ' | tr '\n' ' ')"
	strip_end=$(echo "$strip_end + $(od -An -j $(echo "$tiff_IFD_offset + 2 + 8" | bc) -N 2 -i $output_tmp)*2" | bc)
	tail -c $original_header_size $input_cog | gzip -d > $output_tiff
	tail -c +$((1+$strip_start)) $output_tmp >> $output_tiff 
	tail -c $(("$original_footer_size+$original_header_size")) $input_cog | head -c $original_footer_size | gzip -d >> $output_tiff	
	tiff_size=$(du -b $output_tiff | cut -f1)
	md5_sum=$(md5sum $output_tiff | cut -f1 -d ' ')
	xmlstarlet ed --inplace \
	-u 'xfdu:XFDU/dataObjectSection/dataObject[ @ID = "'$(basename $input_cog -cog.tiff | tr -d '-')'"]/byteStream/fileLocation/@href' -v "./measurement/$(basename $output_tiff)" \
	-u 'xfdu:XFDU/dataObjectSection/dataObject[ @ID = "'$(basename $input_cog -cog.tiff | tr -d '-')'"]/byteStream/checksum' -v "$md5_sum" \
	-u 'xfdu:XFDU/dataObjectSection/dataObject[ @ID = "'$(basename $input_cog -cog.tiff | tr -d '-')'"]/byteStream/@size' -v "$tiff_size" \
	$output_manifest
	rm $input_cog $output_tmp
done
xmlstarlet ed --inplace \
-m '/xfdu:XFDU/metadataSection/metadataObject[ @ID = "processing"]/metadataWrap/xmlData/safe:processing/safe:resource/safe:processing' '/xfdu:XFDU/metadataSection/metadataObject[ @ID = "processing"]/metadataWrap/xmlData' \
-d '/xfdu:XFDU/metadataSection/metadataObject[ @ID = "processing"]/metadataWrap/xmlData/safe:processing[ @name = "COG Conversion"]' \
-i '/xfdu:XFDU/metadataSection/metadataObject[ @ID = "processing"]/metadataWrap/xmlData/safe:processing/safe:resource/safe:processing' -t attr -n 'xmlns' -v 'http://www.esa.int/safe/sentinel-1.0' $output_manifest
sed -i 's/processing xmlns="http:\/\/www.esa.int\/safe\/sentinel-1.0" name="SLC Processing"/processing name="SLC Processing"/g' $output_manifest
sed -i 's/-cog//g' $output_manifest
find . -name '*-cog.xml' -exec sh -c 'for file do mv "$file" "${file%-cog.xml}.xml"; done' sh {} +
CRC_16=$(jacksum -a 'crc:16,1021,FFFF,false,false,0' -X -F '#CHECKSUM' "$output_manifest")
product_without_cog=${product_name%_COG}
grd_name="${product_without_cog%_*}_${CRC_16}"
cd ..
mv -- "$safe_dir" "$grd_name.SAFE"
zip -rm "$grd_name.zip" "$grd_name.SAFE"
mv -- "$grd_name.zip" "$out_dir/"
