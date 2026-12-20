import struct
import unittest
from unittest.mock import patch
import zlib

import provenance

XMP = b"""<x:xmpmeta xmlns:x="adobe:ns:meta/" xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:i="http://iptc.org/std/Iptc4xmpExt/2008-02-29/"><r:RDF><r:Description i:DigitalSourceType="http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia"/></r:RDF></x:xmpmeta>"""


def png_chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))


def box(kind, content):
    return struct.pack(">I", len(content)+8) + kind + content


class ProvenanceTests(unittest.TestCase):
    def test_structured_original_file_labels(self):
        x = b"http://ns.adobe.com/xap/1.0/\0"+XMP
        jpeg = b"\xff\xd8\xff\xe1" + struct.pack(">H",len(x)+2) + x + b"\xff\xd9"
        png = b"\x89PNG\r\n\x1a\n" + png_chunk(b"iTXt",b"XML:com.adobe.xmp\0\1\0\0\0"+zlib.compress(XMP))
        video = box(b"ftyp",b"isom\0\0\0\0isom") + box(b"moov",box(b"uuid",provenance.XMP_UUID + XMP))
        for mime, data in (("image/jpeg",jpeg),("image/png",png),("video/mp4",video)):
            self.assertEqual(provenance.declared_source(data,mime), "iptc")

    def test_plain_text_comments_and_invalid_records_are_not_source_declarations(self):
        fake = b"\x89PNG\r\n\x1a\n" + png_chunk(b"tEXt",b"Description\0"+XMP)
        self.assertIsNone(provenance.declared_source(fake, "image/png"))
        self.assertIsNone(provenance.declared_source(box(b"mdat",XMP),"video/mp4"))
        self.assertFalse(provenance._xmp_generated(XMP.replace(b"DigitalSourceType",b"Caption")))
        self.assertFalse(provenance._xmp_generated(XMP.replace(b"trainedAlgorithmicMedia",b"digitalCapture")))

    def test_validated_content_credential_and_fallback_to_embedded_metadata(self):
        import c2pa
        marker = box(b"uuid", provenance.XMP_UUID + XMP) + box(b"free",b"c2pa")
        with patch.object(c2pa, "Reader") as reader, patch.object(c2pa.Context, "from_dict") as context:
            evidence = reader.return_value.__enter__.return_value
            evidence.get_validation_state.return_value = "Valid"
            evidence.get_active_manifest.return_value = {"assertions":[{"label":"c2pa.actions.v2",
                "data":{"actions":[{"digitalSourceType":next(iter(provenance.SOURCE_TYPES))}]}}]}
            self.assertEqual(provenance.source_record(marker,"video/mp4"),("ai_generated","c2pa"))
            self.assertEqual(context.call_args.args[0]["verify"],{"remote_manifest_fetch":False,"ocsp_fetch":False})
            evidence.get_validation_state.return_value = "Invalid"
            self.assertEqual(provenance.declared_source(marker,"video/mp4"),"iptc")
            self.assertIsNone(provenance.declared_source(box(b"free",b"c2pa"),"video/mp4"))

    def test_namespace_and_xml_bounds(self):
        self.assertFalse(provenance._xmp_generated(XMP.replace(b"Iptc4xmpExt",b"customExt")))
        self.assertFalse(provenance._xmp_generated(b"<!DOCTYPE doc>"+XMP))
        self.assertFalse(provenance._xmp_generated(b" " * provenance.META_LIMIT + XMP))
