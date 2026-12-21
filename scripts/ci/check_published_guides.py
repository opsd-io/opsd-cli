"""Check the pages readers get from the CDN, independently of the site build."""

from html.parser import HTMLParser
import re
import sys
from urllib.parse import urljoin, urlsplit
from urllib.request import urlopen


SITE = "https://opsd.io"


class Page(HTMLParser):
    def __init__(self, html):
        super().__init__()
        self.skip = 0
        self.links = set()
        self.parts = []
        self.feed(html)
        self.close()
        self.text = " ".join("".join(self.parts).split())

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "nav", "template"):
            self.skip += 1
        elif not self.skip and tag == "a":
            target = urlsplit(urljoin(SITE, dict(attrs).get("href") or ""))
            if target.hostname == "opsd.io":
                self.links.add(target.path.rstrip("/"))

    def handle_endtag(self, tag):
        if tag in ("script", "style", "nav", "template"):
            self.skip -= 1
        elif tag in ("p", "pre", "div", "li"):
            self.parts.append(" ")

    def handle_data(self, data):
        if not self.skip:
            self.parts.append(data)


def fetch(path):
    with urlopen(SITE + path, timeout=15) as response:
        if response.geturl().rstrip("/") != SITE + path:
            raise ValueError(f"{path} redirected to {response.geturl()}")
        return response.read().decode("utf-8")


def verify(version, read=fetch):
    def check(path, *markers):
        page = Page(read(path))
        for marker in markers:
            if marker not in page.text:
                raise ValueError(f"{path} missing {marker!r}")
        print(f"Checked {path}")
        return page

    for root, selected in [
        ("/docs", version),
        ("/docs/digitalocean", version),
        (f"/docs/releases/{version}", version),
        ("/docs/releases/0.5.0", "0.5.0"),
    ]:
        installer = check(root + "/installation", f"version={selected}")
        if re.findall(r"\bversion=(\d+\.\d+\.\d+)\b", installer.text) != [selected]:
            raise ValueError(f"{root} has ambiguous installation versions")
        check(root + "/release-packaging", f"/v{selected}/scripts/install.sh")
        check(root + "/setup", selected, "OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0",
              "opsd config profile remove-token work")
        check(root + "/kubernetes-deployment", "git@github.com", "EXPECTED_CONTEXT",
              "--context", "TF_VAR_digitalocean_token")
        preview = check(root + "/quickstart", selected, "43831065", "opsd render manifest")
        evaluation = root + "/doks-evaluation" if "/releases/" in root else "/docs/doks-evaluation"
        if evaluation not in preview.links:
            raise ValueError(f"{root}/quickstart missing link to {evaluation}")
        check(root + "/doks-evaluation", selected, "v0.3.0")
        check(root + "/cli-reference", "opsd diff")
        check(root + "/review-changes", "opsd diff live --manifest demo.yaml")
        check(root + "/exit-pack", "opsd export exit-pack")
    check(f"/changelog/opsd/v{version}", version)


if __name__ == "__main__":
    if len(sys.argv) != 2 or not re.fullmatch(r"v\d+\.\d+\.\d+", sys.argv[1]):
        sys.exit("Expected vX.Y.Z")
    verify(sys.argv[1][1:])
