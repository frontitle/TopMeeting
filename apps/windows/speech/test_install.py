import hashlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import models

class InstallTests(unittest.TestCase):
    def test_decoder_upgrade_preserves_existing_offline_install(self):
        common = b"existing encoder"
        old = b"original decoder"
        new = b"new decoder"
        digest = lambda data: hashlib.sha256(data).hexdigest()
        files = {"encoder": (digest(common), "encoder"), models.DECODER: (digest(new), "decoder")}
        with tempfile.TemporaryDirectory() as tmp, patch.object(models, "FILES", files), patch.object(models, "LEGACY_DIGEST", digest(old)):
            root = Path(tmp)
            legacy = root / models.LEGACY_DECODER
            current = root / models.DECODER
            (root / "encoder").write_bytes(common)
            legacy.write_bytes(old)
            current.write_bytes(b"damaged")
            self.assertTrue(models.models_ready(root))
            self.assertEqual(models.installed_decoder(root), legacy)
            with patch("urllib.request.urlopen", return_value=io.BytesIO(new)) as download:
                models.install(root)
                download.assert_called_once_with("decoder", timeout=60)
            self.assertEqual(models.installed_decoder(root), current)
            self.assertEqual(legacy.read_bytes(), old)
            (root / "encoder").unlink()
            self.assertFalse(models.models_ready(root))

    def test_interrupted_install_reuses_verified_files(self):
        files={name:(hashlib.sha256(name.encode()).hexdigest(),name) for name in ['one','two']}
        with tempfile.TemporaryDirectory() as tmp, patch.object(models,'FILES',files):
            root=Path(tmp)
            with patch('urllib.request.urlopen',side_effect=[io.BytesIO(b'one'),OSError('offline')]):
                with self.assertRaises(OSError): models.install(root)
            self.assertTrue((root/'one').is_file())
            self.assertFalse((root/'two').exists())
            with patch('urllib.request.urlopen',return_value=io.BytesIO(b'two')) as source:
                models.install(root)
                source.assert_called_once_with('two',timeout=60)
            self.assertTrue(all(models.valid(root/name,digest) for name,(digest,_) in files.items()))
if __name__=='__main__':
    unittest.main()
