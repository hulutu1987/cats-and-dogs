"""Create a bounded feed-size JPEG from an already size-checked mobile upload."""
from io import BytesIO
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

try:
    from PIL import Image, ImageOps
except ImportError:
    Image = None


def thumbnail(data, mime, validate=False):
    # Very small images are cheaper to reuse in both views without decoding twice.
    if len(data) < 32_768 and not validate:
        return None
    if Image is not None:
        try:
            if validate:
                with Image.open(BytesIO(data)) as check:
                    check.verify()
            with Image.open(BytesIO(data)) as original:
                # JPEG readers may downsample during decode.
                original.draft("RGB",(720,720))
                original.thumbnail((720,720))
                image = ImageOps.exif_transpose(original).convert("RGB")
                dest = BytesIO()
                image.save(dest,format="JPEG",quality=78)
                preview = dest.getvalue()
        except (OSError,ValueError,SyntaxError,Image.DecompressionBombError):
            if validate:
                raise ValueError("invalid_image")
            return None
    else:
        sips = shutil.which("sips")
        if not sips:
            if validate:
                raise RuntimeError("image_decoder_unavailable")
            return None
        with TemporaryDirectory(prefix="catsdogs-media-") as folder:
            source = Path(folder)/("source.png" if mime == "image/png" else "source.jpg")
            dest = Path(folder)/"preview.jpg"
            source.write_bytes(data)
            try:
                subprocess.run([sips,"-Z","720","-s","format","jpeg","-s","formatOptions","78",str(source),"--out",str(dest)],
                               stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,
                               check=True,timeout=5)
                preview = dest.read_bytes()
            except (OSError,subprocess.SubprocessError):
                if validate:
                    raise ValueError("invalid_image")
                return None
    return preview if len(data)>=32_768 and len(preview)<len(data) else None
