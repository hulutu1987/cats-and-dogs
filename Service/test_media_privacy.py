"""Exercise original provenance and the public media bytes, including legacy migration."""
import base64
import io
from pathlib import Path
import struct
import tempfile
import unittest
import wave
import zlib

from media import prepare_upload
from media_privacy import distributable, _video_matrix
from storage import connect, initialize

ASSETS = Path(__file__).with_name("test_media")
XMP = b'<r xmlns:i="http://iptc.org/std/Iptc4xmpExt/2008-02-29/" creator="Private Photographer"><i:DigitalSourceType>http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia</i:DigitalSourceType></r>'
MARK = b"Private Photographer"


def png_chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))


def png():
    return base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4X8AAAAPhAXAfmYeCAAAAAElFTkSuQmCC")


def marked_png(xmp=XMP):
    raw = png()
    fields = png_chunk(b"iTXt", b"XML:com.adobe.xmp\0\0\0\0\0"+xmp)
    return raw[:-12] + fields + png_chunk(b"caBX", b"c2pa private claims") + raw[-12:]


def movie_box(kind, payload):
    return struct.pack(">I", len(payload) + 8) + kind + payload


class MediaPrivacyTests(unittest.TestCase):
    def test_png_exact_clean_bytes_after_provenance(self):
        original = marked_png()
        upload = prepare_upload({"imageBase64": base64.b64encode(original).decode()}, "post")
        self.assertEqual((upload.ai_label, upload.inspection), ("ai_generated", "iptc"))
        self.assertEqual(upload.data, png())
        self.assertIs(distributable(upload.data, "image/png"), upload.data)

    def test_jpeg_progressive_markers_and_exif_orientation(self):
        from PIL import Image
        image = Image.new("RGB", (64,32), (65,20,150))
        exif = Image.Exif()
        exif[274] = 6
        exif[315] = MARK.decode()
        exif[271] = "Secret Device"
        exif[34853] = {1: "N", 2: (35.0, 12.0, 24.0)}
        stream = io.BytesIO()
        image.save(stream, format="JPEG", exif=exif, progressive=True)
        original = stream.getvalue()
        end_comment = b"\xff\xfe" + (len(MARK)+2).to_bytes(2,"big") + MARK
        result = distributable(original[:-2] + end_comment + b"\xff\xd9", "image/jpeg")
        self.assertNotIn(MARK, result)
        with Image.open(io.BytesIO(result)) as clean:
            self.assertEqual(clean.size, (32,64))
            self.assertEqual(dict(clean.getexif()), {})
        stream = io.BytesIO()
        image.save(stream, format="JPEG", progressive=True)
        plain = stream.getvalue()
        self.assertEqual(distributable(plain, "image/jpeg"), plain)
        self.assertEqual(distributable(plain[:-2]+end_comment+plain[-2:], "image/jpeg"), plain)

    def test_movie_location_xmp_timed_media_and_rotation(self):
        import av
        fixture = (ASSETS/"coast.mp4").read_bytes()
        annotated = io.BytesIO()
        with av.open(io.BytesIO(fixture)) as source, av.open(annotated,"w",format="mov",options={"movflags":"use_metadata_tags"}) as tagged:
            tagged.metadata.update({"com.apple.quicktime.location.ISO6709":"+29.987-086.555/", "artist":MARK.decode(), "com.apple.quicktime.model":"Secret Device"})
            video = source.streams.video[0]
            track = tagged.add_stream_from_template(video, opaque=True)
            track.metadata["handler_name"] = "Private Handler"
            for packet in source.demux(video):
                if packet.dts is not None:
                    packet.stream = track
                    tagged.mux(packet)
        original = bytearray(annotated.getvalue())
        matrix = _video_matrix(original)
        self.assertIsNotNone(matrix)
        rotation = struct.pack(">9i",0,65536,0,-65536,0,0,0,0,1<<30)
        original[matrix:matrix+36] = rotation
        original.extend(movie_box(b"uuid", bytes.fromhex("be7acfcb97a942e89c71999491e3afac")+XMP))
        original.extend(movie_box(b"uuid", b"c2pa private claims"))
        self.assertIn(b"+29.987", original)
        upload = prepare_upload({"videoBase64":base64.b64encode(original).decode()}, "post")
        self.assertEqual(upload.ai_label, "ai_generated")
        for private in (b"+29.987", MARK, b"Secret Device", b"Private Handler", b"c2pa private", b"DigitalSourceType"):
            self.assertNotIn(private, upload.data)
            self.assertNotIn(private, upload.preview)
        at = _video_matrix(upload.data)
        self.assertEqual(upload.data[at:at+36], rotation)
        with av.open(io.BytesIO(upload.data)) as result, av.open(io.BytesIO(original)) as source:
            self.assertEqual(len(list(result.decode(video=0))), len(list(source.decode(video=0))))
            self.assertAlmostEqual(result.duration / av.time_base, source.duration / av.time_base, places=2)
            self.assertEqual(set(s.type for s in result.streams), {"video"})

    def test_hevc_unregistered_encoder_data_and_standard_captions(self):
        from media_privacy import _public_sei
        import av
        stream = io.BytesIO()
        with av.open(stream, "w", format="mp4") as dest:
            video = dest.add_stream("libx265",rate=5)
            video.width, video.height, video.pix_fmt = 64,64,"yuv420p"
            video.options = {"x265-params":"pools=1:frame-threads=1:log-level=error"}
            for i in range(3):
                frame = av.VideoFrame(64,64,"yuv420p")
                for plane in frame.planes:
                    plane.update(bytes([80+i])*plane.buffer_size)
                for packet in video.encode(frame):
                    dest.mux(packet)
            for packet in video.encode():
                dest.mux(packet)
        original = stream.getvalue()
        self.assertIn(b"x265",original)
        clean = distributable(original,"video/mp4")
        self.assertNotIn(b"x265",clean)
        with av.open(io.BytesIO(original)) as source, av.open(io.BytesIO(clean)) as result:
            self.assertEqual([f.to_image().tobytes() for f in source.decode()], [f.to_image().tobytes() for f in result.decode()])
        cc = b"\xb5\x00\x31GA94\x03CAPTION"
        caption = bytes([4,len(cc)]) + cc
        sei = b"\x06" + bytes([5,len(MARK)]) + MARK + caption + b"\x80"
        self.assertEqual(_public_sei(sei,1), b"\x06" + caption + b"\x80")

    def test_audio_drops_author_and_has_identical_pcm_samples(self):
        raw = io.BytesIO()
        with wave.open(raw, "wb") as out:
            out.setparams((1,2,16000,0,"NONE","not compressed"))
            out.writeframes(b"\x21\x04"*5000)
        clean = raw.getvalue()
        chunk = b"LIST" + struct.pack("<I", len(MARK)) + MARK
        dirty = clean[:4] + struct.pack("<I", len(clean)-8+len(chunk)) + clean[8:] + chunk
        self.assertEqual(distributable(dirty,"audio/wav"), clean)
        voice = (ASSETS/"tone.m4a").read_bytes() + movie_box(b"uuid", MARK)
        safe = distributable(voice, "audio/mp4")
        self.assertNotIn(MARK,safe)
        import av
        with av.open(io.BytesIO(safe)) as processed, av.open(io.BytesIO(voice)) as source:
            def decoded_audio(source):
                for frame in source.decode(audio=0):
                    channels = 1 if frame.format.is_planar else len(frame.layout.channels)
                    used = frame.samples * frame.format.bytes * channels
                    yield tuple(bytes(plane)[:used] for plane in frame.planes)
            self.assertEqual(list(decoded_audio(processed)), list(decoded_audio(source)))

    def test_history_sanitized_before_listening_and_status_preserved(self):
        from PIL import Image
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/"history.sqlite3"
            initialize(path)
            db = connect(path)
            try:
                db.execute("INSERT INTO users(email,name,password,recovery) VALUES('local@example.test','作者','x','x')")
                db.execute("INSERT INTO posts(author,body,visibility,created) VALUES(1,'旧照片','public',1)")
                db.execute("INSERT INTO images VALUES(1,'image/png',?)",(marked_png(),))
                cover = io.BytesIO()
                Image.new("RGB",(4,4)).save(cover,format="JPEG",comment=MARK)
                db.execute("INSERT INTO thumbnails VALUES(1,?)",(cover.getvalue(),))
                db.execute("DELETE FROM migrations WHERE name='media_privacy_v1'")
                db.execute("INSERT OR IGNORE INTO media_labels(post) VALUES(1)")
                initialize(path)
                self.assertEqual(db.execute("SELECT data FROM images").fetchone()[0],png())
                self.assertNotIn(MARK, db.execute("SELECT data FROM thumbnails").fetchone()[0])
                self.assertEqual(tuple(db.execute("SELECT label,inspection FROM media_labels").fetchone()), ("ai_generated","iptc"))
                self.assertEqual(db.execute("SELECT review_status FROM posts WHERE id=1").fetchone()[0], "pending")
                rev = db.execute("SELECT revision FROM state").fetchone()[0]
                initialize(path)
                self.assertEqual(db.execute("SELECT revision FROM state").fetchone()[0], rev)
                db.execute("DELETE FROM migrations WHERE name='media_privacy_v1'")
                db.execute("UPDATE images SET data=X'0000'")
                with self.assertRaisesRegex(RuntimeError, "images row 1"):
                    initialize(path)
                self.assertIsNone(db.execute("SELECT 1 FROM migrations WHERE name='media_privacy_v1'").fetchone())
            finally:
                db.close()
