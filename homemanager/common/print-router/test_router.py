import tempfile, unittest, zipfile
from pathlib import Path
from router import route


class RouterTest(unittest.TestCase):
    def test_route(self):
        with tempfile.TemporaryDirectory() as tmp:
            d, i, s = Path(tmp) / "dl", Path(tmp) / "inbox", Path(tmp) / "state.json"
            d.mkdir()
            (d / "old.stl").write_text("old")
            self.assertEqual(route(d, i, s, settle=0), [])  # baseline
            (d / "new.stl").write_text("x")
            (d / "empty.3mf").write_text("")
            (d / "half.stl").write_text("x")
            (d / "half.stl.part").write_text("x")
            (d / "notes.pdf").write_text("x")
            for name, member in (("models.zip", "a/b.stl"), ("photos.zip", "a.jpg")):
                with zipfile.ZipFile(d / name, "w") as z:
                    z.writestr(member, "x")
            (d / "broken.zip").write_text("nope")
            self.assertEqual(route(d, i, s, settle=0), ["models.zip", "new.stl"])
            self.assertTrue((d / "old.stl").exists() and (d / "photos.zip").exists())


if __name__ == "__main__":
    unittest.main()
