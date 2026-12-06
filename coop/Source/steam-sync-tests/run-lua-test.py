import sys, pathlib, subprocess, tempfile
mod = pathlib.Path(sys.argv[1]).read_text()
test = pathlib.Path(sys.argv[2]).read_text().replace("__EMBEDDED_MOD__", mod)
with tempfile.TemporaryDirectory() as d:
    f = pathlib.Path(d) / "t.lua"; f.write_text(test)
    sys.exit(subprocess.call(["lua5.4", str(f)]))
