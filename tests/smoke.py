"""Live, read-only acceptance checks for an AWS ALB or Azure Gateway URL."""
import argparse
from urllib.request import Request, urlopen
from urllib.parse import urlsplit

from check import References, local_references


def fetch(url):
    request = Request(url, headers={"User-Agent": "MigrationLabSmoke/1.0"})
    with urlopen(request, timeout=30) as response:
        assert response.status == 200, url
        return response.read(), response.geturl()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base_url", help="http://ALB-generated-name or http://gateway-ip")
    args = parser.parse_args()
    base = args.base_url.rstrip("/")
    parsed = urlsplit(base)
    if parsed.scheme != "http" or not parsed.netloc or parsed.path or parsed.query or parsed.fragment:
        parser.error("Specify an HTTP gateway origin only.")
    check_origin(base)


def check_origin(base):
    landing, _ = fetch(base + "/")
    for app in ("app1", "app2", "app3"):
        assert f'href="/{app}/"'.encode() in landing
        body, _ = fetch(f"{base}/{app}/health.html")
        assert body.decode().strip() == f"OK {app}", f"Wrong backend for {app}"
        page, resolved = fetch(f"{base}/{app}/")
        html = page.decode("utf-8-sig")
        markup = References()
        markup.feed(html)
        assert markup.marker == app, f"Wrong application content for {app}"
        assets = set(local_references(html, resolved))
        assert assets, f"No local assets in {app}"
        for path in sorted(assets):
            assert path.startswith(f"/{app}/"), f"Asset escaped the path: {path}"
            fetch(base + path)
        print(f"PASS {app}: correct page, health, and {len(assets)} local assets")


if __name__ == "__main__":
    main()
