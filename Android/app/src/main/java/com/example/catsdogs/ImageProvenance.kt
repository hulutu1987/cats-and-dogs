package com.example.catsdogs

import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.helpers.DefaultHandler
import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream
import java.io.StringReader
import java.util.zip.CRC32
import java.util.zip.InflaterInputStream
import javax.xml.parsers.SAXParserFactory

/**
 * Only used when a photo must be converted on this device. Originals that the
 * server accepts are sent unchanged for full IPTC and C2PA verification.
 */
internal object ImageProvenance {
    const val MAX_XMP = 512 * 1024
    private const val IPTC = "http://iptc.org/std/Iptc4xmpExt/2008-02-29/"
    private const val RDF = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    private const val SOURCE = "DigitalSourceType"
    private val types = listOf("http", "https").flatMap { scheme ->
        listOf("trainedAlgorithmicMedia", "compositeWithTrainedAlgorithmicMedia").map {
            "$scheme://cv.iptc.org/newscodes/digitalsourcetype/$it"
        }
    }
    private val xmpHeader = "http://ns.adobe.com/xap/1.0/\u0000".toByteArray()
    private val pngHeader = "XML:com.adobe.xmp\u0000".toByteArray()
    private val c2paUuid = java.util.UUID.fromString("d8fec3d6-1b0e-483c-9297-5828877ec481")

    class GenerationDeclared : IOException("检测到 AI 生成的图片，请改用自己创作的图片。")
    class NeedsOriginal : IOException("无法在转换时保留内容凭据。请选择 4 MiB 以内的 JPEG 或 PNG 原图。")

    // Do not treat free text, prompts, arbitrary XML fields or an unverified
    // credential as an AI declaration. Never allow an XMP packet to load a DTD.
    fun checkXmp(bytes: ByteArray) {
        if (bytes.size > MAX_XMP) throw NeedsOriginal()
        val xml = bytes.toString(Charsets.UTF_8).trim('\u0000', '\uFEFF', ' ', '\n', '\t', '\r')
        if (xml.contains("<!DOCTYPE", ignoreCase = true)) throw NeedsOriginal()
        var generated = false
        val handler = object : DefaultHandler() {
            var value: StringBuilder? = null
            override fun resolveEntity(publicId: String?, systemId: String?) = InputSource(StringReader(""))
            override fun startElement(uri: String, localName: String, qName: String, a: Attributes) {
                if (a.getValue(IPTC, SOURCE)?.trim() in types) generated = true
                if (uri == IPTC && localName == SOURCE) {
                    if (a.getValue(RDF, "resource")?.trim() in types) generated = true
                    value = StringBuilder()
                }
            }
            override fun characters(ch: CharArray, start: Int, length: Int) {
                value?.append(ch, start, length)
            }
            override fun endElement(uri: String, localName: String, qName: String) {
                if (uri == IPTC && localName == SOURCE) {
                    if (value?.toString()?.trim() in types) generated = true
                    value = null
                }
            }
        }
        try {
            val parser = SAXParserFactory.newInstance().apply { isNamespaceAware = true }.newSAXParser()
            parser.parse(InputSource(StringReader(xml)), handler)
        } catch (_: Exception) {
            throw NeedsOriginal()
        }
        if (generated) throw GenerationDeclared()
    }

    private fun ByteArray.hasPrefix(prefix: ByteArray) =
        size >= prefix.size && prefix.indices.all { this[it] == prefix[it] }

    private fun DataInputStream.packet(length: Int): ByteArray {
        if (length !in 0..MAX_XMP) throw NeedsOriginal()
        return ByteArray(length).also { readFully(it) }
    }

    private fun DataInputStream.discard(size: Long) {
        var remaining = size
        while (remaining > 0) {
            val n = skip(remaining)
            if (n <= 0) { readByte(); remaining-- } else remaining -= n
        }
    }

    private fun DataInputStream.jpeg() {
        while (readUnsignedByte() == 0xff) {
            var tag = readUnsignedByte()
            while (tag == 0xff) tag = readUnsignedByte()
            if (tag == 0xda || tag == 0xd9) return
            val length = readUnsignedShort() - 2
            if (length < 0) throw NeedsOriginal()
            if (tag != 0xe1 && tag != 0xeb) { discard(length.toLong()); continue }
            val payload = packet(length)
            if (tag == 0xe1 && payload.hasPrefix(xmpHeader)) {
                checkXmp(payload.copyOfRange(xmpHeader.size, payload.size))
            }
            if (tag == 0xeb && payload.size >= 16 && payload[0] == 74.toByte() && payload[1] == 80.toByte()
                && String(payload, 12, 4, Charsets.US_ASCII) == "jumb") throw NeedsOriginal()
        }
    }

    private fun DataInputStream.png() {
        discard(8)
        while (true) {
            val n = readInt()
            if (n < 0) throw NeedsOriginal()
            val tag = packet(4)
            when (tag.toString(Charsets.US_ASCII)) {
                "IEND" -> return
                "caBX" -> throw NeedsOriginal()
                "iTXt" -> {
                    val prefix = packet(minOf(n, pngHeader.size))
                    if (!prefix.contentEquals(pngHeader)) {
                        discard(n.toLong() - prefix.size + 4)
                        continue
                    }
                    val payload = prefix + packet(n - prefix.size)
                    val crc = CRC32().apply { update(tag); update(payload) }
                    if (crc.value.toInt() != readInt()) throw NeedsOriginal()
                    var start = pngHeader.size
                    if (n < start + 4) throw NeedsOriginal()
                    val compressed = payload[start++].toInt()
                    if (payload[start++].toInt() != 0) throw NeedsOriginal()
                    repeat(2) {
                        while (start < n && payload[start] != 0.toByte()) start++
                        if (start++ >= n) throw NeedsOriginal()
                    }
                    val xmp = payload.copyOfRange(start, n)
                    when (compressed) {
                        0 -> checkXmp(xmp)
                        1 -> InflaterInputStream(xmp.inputStream()).use { src ->
                            val bytes = java.io.ByteArrayOutputStream()
                            src.copyLimited(bytes, MAX_XMP.toLong())
                            checkXmp(bytes.toByteArray())
                        }
                        else -> throw NeedsOriginal()
                    }
                }
                else -> discard(n.toLong() + 4)
            }
        }
    }

    private fun DataInputStream.webP() {
        discard(4)
        var remaining = Integer.reverseBytes(readInt()).toLong() - 4
        if (packet(4).toString(Charsets.US_ASCII) != "WEBP") throw NeedsOriginal()
        while (remaining >= 8) {
            val tag = packet(4).toString(Charsets.US_ASCII)
            val n = Integer.reverseBytes(readInt())
            if (n < 0 || n > remaining - 8) throw NeedsOriginal()
            when (tag) {
                "C2PA" -> throw NeedsOriginal()
                "XMP " -> checkXmp(packet(n))
                else -> discard(n.toLong())
            }
            if (n % 2 != 0) readByte()
            remaining -= 8L + n + n % 2
        }
    }

    // HEIC/AVIF carry XMP in an image item (read by the system metadata
    // reader) and credentials in a top-level ISO BMFF UUID box.
    private fun DataInputStream.isoBoxes() {
        while (true) {
            val first = read()
            if (first < 0) return
            val size = (first.toLong() shl 24) + (readUnsignedByte() shl 16) + readUnsignedShort()
            val type = packet(4).toString(Charsets.US_ASCII)
            val payload = when (size) {
                0L -> Long.MAX_VALUE
                1L -> readLong().also { if (it < 16) throw NeedsOriginal() } - 16
                else -> size - 8
            }
            if (payload < 0) throw NeedsOriginal()
            val uuid = type == "uuid" && payload >= 16
            if (uuid && java.util.UUID(readLong(), readLong()) == c2paUuid) throw NeedsOriginal()
            if (size == 0L) return
            discard(payload - if (uuid) 16 else 0)
        }
    }

    fun checkBeforeConversion(input: InputStream, mime: String?) {
        val data = DataInputStream(input.buffered())
        when (mime) {
            "image/jpeg" -> {
                if (data.readUnsignedShort() != 0xffd8) throw NeedsOriginal()
                data.jpeg()
            }
            "image/png" -> data.png()
            "image/webp" -> data.webP()
            "image/heic", "image/heif", "image/avif" -> data.isoBoxes()
        }
    }
}
