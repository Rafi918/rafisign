import json
import os
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from siboot import update


@patch.dict(os.environ, SIBOOT_BASE="")
class OriginTests(unittest.TestCase):
    def test_pin_all_downloads(self):
        client = Mock()
        client.get.return_value.text.return_value = json.dumps({
            "ref": "refs/heads/main", "object": {"type": "commit", "sha": "c"*40}})
        manifests, downloads = update.sources(client)
        self.assertEqual(manifests, ["https://raw.githubusercontent.com/Rafi918/rafisign/" + "c"*40])
        self.assertTrue(all(url.endswith("c"*40) for url in downloads))

    def test_api_rate_limit(self):
        client = Mock()
        client.get.return_value.ok = False
        manifests, _ = update.sources(client)
        self.assertEqual(manifests, ["https://raw.githubusercontent.com/Rafi918/rafisign/main"])

    def test_reject_wrong_ref(self):
        client = Mock()
        client.get.return_value.text.return_value = json.dumps({
            "ref": "refs/heads/dev", "object": {"type": "commit", "sha": "a"*40}})
        with self.assertRaises(RuntimeError):
            update.sources(client)


if __name__ == "__main__":
    unittest.main()
