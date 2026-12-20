package com.example.catsdogs

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.IOException
import java.util.zip.CRC32
import java.util.zip.DeflaterOutputStream
import org.junit.Assert.*
import org.junit.Test

class PublicationPolicyTest {
    private val ns = "http://iptc.org/std/Iptc4xmpExt/2008-02-29/"
    private val source = "http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia"
    private val attr = """<x xmlns:i="$ns" i:DigitalSourceType="$source"/>"""
    private val element = """<x xmlns:i="$ns"><i:DigitalSourceType>$source</i:DigitalSourceType></x>"""
    private val png = byteArrayOf(-119,80,78,71,13,10,26,10)
    private val key = "XML:com.adobe.xmp\u0000".toByteArray()
    private fun data(write: DataOutputStream.() -> Unit): ByteArray {
        val bytes = ByteArrayOutputStream()
        DataOutputStream(bytes).use(write)
        return bytes.toByteArray()
    }
    private fun chunk(tag: String, value: ByteArray = byteArrayOf()) = data {
        writeInt(value.size)
        writeBytes(tag)
        write(value)
        writeInt(CRC32().apply { update(tag.toByteArray()); update(value) }.value.toInt())
    }
    private fun compress(value: ByteArray): ByteArray {
        val bytes = ByteArrayOutputStream()
        DeflaterOutputStream(bytes).use { it.write(value) }
        return bytes.toByteArray()
    }
    private fun inspect(data: ByteArray, mime: String = "image/png") =
        ImageProvenance.checkBeforeConversion(data.inputStream(), mime)

    @Test fun generatedAndCompositeXmpForms() {
        val rdf = """<i:DigitalSourceType xmlns:i="$ns" xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" r:resource="$source"/>"""
        for (xml in listOf(attr, element, rdf)) {
            for (packet in listOf(xml, xml.replace("http://cv", "https://cv").replace(
                "trainedAlgorithmicMedia", "compositeWithTrainedAlgorithmicMedia"))) {
                assertThrows(ImageProvenance.GenerationDeclared::class.java) {
                    ImageProvenance.checkXmp(packet.toByteArray())
                }
            }
            ImageProvenance.checkXmp(xml.replace(ns, "http://example.invalid/").toByteArray())
            ImageProvenance.checkXmp(xml.replace("DigitalSourceType", "Title").toByteArray())
            ImageProvenance.checkXmp(xml.replace("trainedAlgorithmicMedia", "digitalCapture").toByteArray())
        }
    }

    @Test fun pngExaminesOnlyStructuredMetadataIncludingCompressedItxt() {
        val end = chunk("IEND")
        for (value in listOf(
            key + byteArrayOf(0,0,0,0) + element.toByteArray(),
            key + byteArrayOf(1,0,0,0) + compress(attr.toByteArray())
        )) {
            assertThrows(ImageProvenance.GenerationDeclared::class.java) {
                inspect(png + chunk("IDAT", ByteArray(4 * 1024 * 1024)) + chunk("iTXt", value) + end)
            }
            inspect(png + chunk("tEXt", value) + end)
            inspect(png + chunk("iTXt", "Caption".toByteArray() + value) + end)
        }
    }

    @Test fun jpegAcceptsCaptionsButRejectsXmpInApp1() {
        fun jpg(tag: Int) = data {
            writeShort(0xffd8)
            writeShort(tag)
            val bytes = ("http://ns.adobe.com/xap/1.0/\u0000" + attr).toByteArray()
            writeShort(bytes.size + 2); write(bytes); writeShort(0xffda)
        }
        assertThrows(ImageProvenance.GenerationDeclared::class.java) { inspect(jpg(0xffe1), "image/jpeg") }
        inspect(jpg(0xfffe), "image/jpeg")
    }

    @Test fun webPChecksXmpChunk() {
        val bytes = element.toByteArray()
        val raw = data {
            writeBytes("RIFF")
            writeInt(Integer.reverseBytes(12 + bytes.size + (bytes.size % 2)))
            writeBytes("WEBPXMP ")
            writeInt(Integer.reverseBytes(bytes.size))
            write(bytes)
            if (bytes.size % 2 == 1) writeByte(0)
        }
        assertThrows(ImageProvenance.GenerationDeclared::class.java) { inspect(raw, "image/webp") }
    }

    @Test fun credentialsNeedingVerificationAreNotCalledAI() {
        val failure = assertThrows(ImageProvenance.NeedsOriginal::class.java) {
            inspect(png + chunk("caBX") + chunk("IEND"))
        }
        assertFalse(failure.message!!.contains("AI"))
        val manifest = java.util.UUID.fromString("d8fec3d6-1b0e-483c-9297-5828877ec481")
        val file = data {
            writeInt(12); writeBytes("ftypheic")
            writeInt(24); writeBytes("uuid")
            writeLong(manifest.mostSignificantBits); writeLong(manifest.leastSignificantBits)
        }
        assertThrows(ImageProvenance.NeedsOriginal::class.java) { inspect(file, "image/heic") }
        inspect(file.copyOf(12), "image/heic")
    }

    @Test fun doctypeAndDecompressionLimitAreRejectedBeforeConversion() {
        assertThrows(ImageProvenance.NeedsOriginal::class.java) {
            ImageProvenance.checkXmp("<!DOCTYPE source><source/>".toByteArray())
        }
        val excess = compress(ByteArray(ImageProvenance.MAX_XMP + 1))
        assertThrows(IOException::class.java) {
            inspect(png + chunk("iTXt",key + byteArrayOf(1,0,0,0) + excess) + chunk("IEND"))
        }
    }

    @Test fun policyRejectionRetainsOtherMediaAndTextAndFollowsReordering() {
        val normal = Attachment("image")
        val draft = StudioDraft(id="d", text="original", key="k", deviceModel="test",
            media=mutableListOf(normal, Attachment("video")))
        draft.noteRejection(-1)
        draft.noteRejection(3)
        assertNull(draft.requiredChange())
        draft.noteRejection(1)
        assertTrue(draft.requiredChange()!!.startsWith("第 2 个附件"))
        assertEquals("original", draft.text)
        java.util.Collections.swap(draft.media,0,1)
        assertTrue(draft.requiredChange()!!.startsWith("第 1 个附件"))
        draft.media.removeAt(0)
        assertEquals(listOf(normal), draft.media)
        assertNull(draft.requiredChange())
    }

    @Test fun oldConversionsRequireReselectionWhileOriginalsStayAvailable() {
        assertTrue(Attachment("image", converted=true).needsRemoval)
        assertFalse(Attachment("image", converted=true, checkedBeforeConversion=true).needsRemoval)
        assertFalse(Attachment("image", aiLabel="likely_ai").needsRemoval)
        assertTrue(Attachment("video", remoteId="legacy", aiLabel="ai_generated").needsRemoval)
    }

    @Test fun postReportsAndExplicitErrorsAreScopedToMedia() {
        assertTrue(ReportTarget.post("1").isPost)
        assertFalse(ReportTarget.profile("2","1","").isPost)
        assertFalse(ReportTarget.post("1","5").isPost)
        assertTrue(HttpFailure(422,"test","ai_media_prohibited",1).isProhibitedMedia)
        assertTrue(HttpFailure(400,"test","ai_media_prohibited").isProhibitedMedia)
        assertFalse(HttpFailure(422,"test","wrong_format").isProhibitedMedia)
    }
}
