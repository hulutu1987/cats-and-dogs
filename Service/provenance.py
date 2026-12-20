"""Read explicit generation declarations embedded in the original media."""
from io import BytesIO
import json
import logging
import struct
from xml.etree import ElementTree
import zlib

META_LIMIT = 512 * 1024
IPTC = "{http://iptc.org/std/Iptc4xmpExt/2008-02-29/}DigitalSourceType"
RDF = "{http://www.w3.org/1999/02/22-rdf-syntax-ns#}resource"
XMP_UUID = bytes.fromhex("be7acfcb97a942e89c71999491e3afac")
SOURCE_TYPES = {f"{scheme}://cv.iptc.org/newscodes/digitalsourcetype/{kind}"
                for scheme in ("http", "https") for kind in
                ("trainedAlgorithmicMedia", "compositeWithTrainedAlgorithmicMedia")}


def _xmp_generated(packet):
    if len(packet) > META_LIMIT or b"<!DOCTYPE" in packet.upper():
        return False
    try:
        root = ElementTree.fromstring(packet.strip(b"\x00 \t\n\r"))
    except (ElementTree.ParseError, ValueError):
        return False
    for element in root.iter():
        if element.get(IPTC, "").strip() in SOURCE_TYPES:
            return True
        if element.tag == IPTC and ((element.text or "").strip() in SOURCE_TYPES
                                    or element.get(RDF, "").strip() in SOURCE_TYPES):
            return True
    return False


def _png_packets(data):
    offset = 8
    while offset + 12 <= len(data):
        size, tag = struct.unpack_from(">I4s", data, offset)
        end = offset + 8 + size
        if end + 4 > len(data) or tag == b"IEND":
            return
        if tag == b"iTXt" and size <= META_LIMIT:
            chunk = data[offset + 8:end]
            if zlib.crc32(tag + chunk) == struct.unpack_from(">I", data, end)[0]:
                key, _, rest = chunk.partition(b"\0")
                if key == b"XML:com.adobe.xmp" and len(rest) >= 4 and rest[1] == 0:
                    fields = rest[2:].split(b"\0", 2)
                    if len(fields) == 3:
                        if rest[0] == 0:
                            yield fields[-1]
                        elif rest[0] == 1:
                            try:
                                decoder = zlib.decompressobj()
                                result = decoder.decompress(fields[-1], META_LIMIT + 1)
                                if decoder.eof and len(result) <= META_LIMIT:
                                    yield result
                            except zlib.error:
                                pass
        offset = end + 4


def _jpeg_packets(data):
    offset = 2
    xmp = b"http://ns.adobe.com/xap/1.0/\0"
    while offset + 4 <= len(data) and data[offset] == 255:
        while offset + 1 < len(data) and data[offset + 1] == 255:
            offset += 1
        if offset + 4 > len(data) or data[offset + 1] in (0xDA, 0xD9):
            break
        size = int.from_bytes(data[offset + 2:offset + 4], "big")
        stop = offset + 2 + size
        if size < 2 or stop > len(data):
            break
        if data[offset + 1] == 0xE1 and data.startswith(xmp, offset + 4):
            yield data[offset + 4 + len(xmp):stop]
        offset = stop


def _movie_packets(data, start, stop, depth=0):
    while start + 8 <= stop and depth <= 6:
        size, tag = struct.unpack_from(">I4s", data, start)
        payload = start + 8
        if size == 1:
            if payload + 8 > stop:
                return
            size = struct.unpack_from(">Q", data, payload)[0]
            payload += 8
        end = start + size if size else stop
        if end < payload or end > stop:
            return
        if tag == b"uuid" and end - payload <= META_LIMIT + 16 and data[payload:payload + 16] == XMP_UUID:
            yield data[payload + 16:end]
        elif tag in (b"XMP_", b"xml ") and end - payload <= META_LIMIT:
            yield data[payload + (4 if tag == b"xml " else 0):end]
        elif tag in (b"moov", b"udta", b"meta"):
            yield from _movie_packets(data, payload + (4 if tag == b"meta" else 0), end, depth + 1)
        start = end


def _signed_generated(data, mime):
    if b"c2pa" not in data:
        return False
    try:
        import c2pa
        settings = {"verify": {"remote_manifest_fetch": False, "ocsp_fetch": False}}
        with c2pa.Context.from_dict(settings) as context:
            with c2pa.Reader(mime, BytesIO(data), context=context) as reader:
                state = str(reader.get_validation_state()).lower().split(".")[-1]
                if state not in ("valid", "trusted"):
                    return False
                manifest = reader.get_active_manifest() or {}
                if isinstance(manifest, str):
                    manifest = json.loads(manifest)
                for assertion in manifest.get("assertions", []):
                    if assertion.get("label", "").split(".")[:2] == ["c2pa", "actions"]:
                        for action in assertion.get("data", {}).get("actions", []):
                            if action.get("digitalSourceType") in SOURCE_TYPES:
                                return True
    except Exception as error:
        # The SDK raises its own exception types for missing and malformed manifests.
        logging.getLogger(__name__).debug("Embedded credential unavailable (%s)", type(error).__name__)
    return False


def declared_source(data, mime):
    if mime == "image/jpeg":
        packets = _jpeg_packets(data)
    elif mime == "image/png":
        packets = _png_packets(data)
    elif mime in ("video/mp4", "video/quicktime"):
        packets = _movie_packets(data, 0, len(data))
    else:
        return None
    if _signed_generated(data, mime):
        return "c2pa"
    if any(_xmp_generated(packet) for packet in packets):
        return "iptc"
    return None


def source_record(data, mime):
    source = declared_source(data, mime)
    return ("ai_generated", source) if source else (None, "metadata_only")


def public_source(label, inspection):
    """Earlier uploads stored a declaration without distinguishing the evidence type."""
    if label != "ai_generated":
        return None
    return {"iptc":"iptc", "c2pa":"c2pa", "declared":"recorded"}.get(inspection)
