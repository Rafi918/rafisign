"""Exercise the actual installer JavaScript without credentials or a browser."""
from pathlib import Path
import shutil
import subprocess
import unittest


@unittest.skipUnless(shutil.which("node"), "Node.js required for installer page tests")
class InstallerPage(unittest.TestCase):
    def test_stopped_signin_report_and_timeout(self):
        page = (Path(__file__).resolve().parents[1] / "siboot/web.html").read_text()
        js = page.split("<script>", 1)[1].split("</script>", 1)[0]
        subprocess.run(["node", "--check"], input=js, text=True, check=True)
        # Load the same functions the page uses, leaving DOM setup aside.
        parts = [js[js.index(start):js.index(end)] for start, end in [
            ("const cancelled =", "const buildOf ="),
            ("async function localJSON", "let pollNumber"),
            ("function authReport", "const reconnectLabel")]]
        subprocess.run(["node"], input="\n".join(parts) + r"""
const assert = require('node:assert/strict');
const run = {error:'TLS: reset 123456 a@b.com', steps:[{key:'signin', state:'failed'}]};
assert.ok(authStopped(run));
assert.ok(!authStopped({...run,error:'Install cancelled.'}));
assert.ok(!authStopped({...run,running:true}));
assert.ok(!authStopped({...run,steps:[]}));
assert.ok(authStopped({...run,steps:[],error:'Apple code 1100'}));
assert.equal(authReport(run,{paired:true,vpn:false,name:'Secret'}),
  'RafiBoot\nstep=signin\nphase=TLS\napple1100=no\npaired=yes\nvpn=no\ndeveloperMode=unknown');
let calls = 0;
global.fetch = async (_, {signal}) => {
  calls++;
  return {ok:true, json:() => new Promise((resolve,reject) => {
    signal.addEventListener('abort', () => reject(new Error('timeout')));
  })};
};
(async () => {
  await assert.rejects(localJSON('api/action',{method:'POST'},5), /timeout/);
  assert.equal(calls,1);
})().catch(err => { console.error(err); process.exitCode = 1; });
""", text=True, check=True, timeout=5)


if __name__ == "__main__":
    unittest.main()
