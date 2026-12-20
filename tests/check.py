"""Validate the domain-free routing contract and pinned source archives offline."""
import hashlib
from html.parser import HTMLParser
import ipaddress
from pathlib import Path, PurePosixPath
import re
import sys
import io
from urllib.parse import urljoin, urlsplit, unquote
import zipfile

SITES = {
    "2165_neon_carbon": ("app1", 8081),
    "2162_stackcraft": ("app2", 8082),
    "2164_compass": ("app3", 8083),
}


class References(HTMLParser):
    def __init__(self):
        super().__init__()
        self.urls = []
        self.marker = None

    def handle_starttag(self, tag, attrs):
        for key, value in attrs:
            if key in ("href", "src", "poster") and value:
                self.urls.append(value)
            if key == "data-migration-app":
                self.marker = value


def local_references(html, page_url):
    """Ignore external origins, data URLs, and same-document anchors."""
    parser = References()
    parser.feed(html)
    here = urlsplit(page_url)
    for value in parser.urls:
        if value.startswith("#"):
            continue
        parts = urlsplit(urljoin(page_url, value))
        if parts.scheme == here.scheme and parts.netloc == here.netloc:
            yield unquote(parts.path)


def verify_configuration():
    tf = "\n".join(p.read_text() for p in Path("infra").glob("*.tf"))
    flat = re.sub(r"\s+", "", tf)
    assert not re.search(r'aws_route53|azurerm_(private_)?dns_|variable"(domain|acm_arn|pfx_secret_arn|vault_certificate_uri|vault_id)"', flat)
    for field in ("associate_public_ip_address", "publicly_accessible",
                  "public_data_endpoint_enabled", "map_public_ip_on_launch"):
        assert field + "=false" in flat
    for scope in ("10.10.0.0/16", "10.20.0.0/16", "10.30.0.0/16"):
        assert str(ipaddress.ip_network(scope)) in tf
    assert 'ip_addresses=var.backends' in flat
    assert 'setproduct(keys(local.apps),["web0","web1"])' in flat
    assert 'path_pattern{values=["/${each.key}","/${each.key}/*"]}' in flat
    assert 'paths=["/${path_rule.key}","/${path_rule.key}/*"]' in flat
    assert 'rule_type="PathBasedRouting"' in flat
    assert 'path="/${each.key}/health.html"' in flat
    assert 'path="/${probe.key}/health.html"' in flat
    assert 'default_backend_http_settings_name="app1"' in flat
    assert 'protocol="HTTPS"' not in flat and 'protocol="Https"' not in flat
    for _, (app, port) in SITES.items():
        assert f"{app}={port}" in flat
    assert "8081-8083" in flat
    bootstrap = Path("apps/install.ps1").read_text()
    for archive_name, (app, port) in SITES.items():
        assert f"'{archive_name}' = @{{ App = '{app}'; Port = {port} }}" in bootstrap
    assert 'Join-Path $root $app' in bootstrap
    assert 'Copy-Item "$extracted\\*" $appRoot' in bootstrap
    assert 'New-Website -Name $app -Port $port -PhysicalPath $root' in bootstrap
    assert 'Set-Content "$appRoot\\health.html" "OK $app"' in bootstrap
    assert 'Gateway HTTP lab' in bootstrap and '8081-8083' in bootstrap
    assert 'Get-SECSecretValue' not in bootstrap and 'AddSslCertificate' not in bootstrap
    assert 'Read-S3Object' in bootstrap and 'migration/sites/$zip' in bootstrap
    assert 'each.value - 8000' in tf and 'each.value-8000' not in tf
    assert 'tooplate.com/zip-templates/' not in bootstrap
    assert len(bootstrap.encode() + Path("apps/SHA256SUMS").read_bytes()) < 16_384
    print("Verified path rules, backend ports, probes, no DNS/cert resources, and private addressing.")


def verify_archive(archive, name, app):
    assert archive.testzip() is None
    files = set(archive.namelist())
    for member in files:
        assert member.startswith(name + "/")
        assert ".." not in PurePosixPath(member).parts and "\\" not in member
    page = archive.read(name + "/index.html").decode("utf-8-sig")
    parser = References()
    parser.feed(page)
    # The bootstrap removes this specific Cloudflare-only placeholder.
    page = re.sub(r'href="/cdn-cgi/l/email-protection[^"]*"', 'href="#contact"', page)
    base = f"http://demo.invalid/{app}/"
    served = {f"/{app}/{member.removeprefix(name + '/')}" for member in files}
    refs = list(local_references(page, base))
    assert len(refs) >= 3, f"No local assets in {name}"
    for ref in refs:
        assert ref.startswith(f"/{app}/"), f"Asset escaped app path: {ref}"
        assert ref in served, f"Missing asset: {name} {ref}"
    # All relative CSS url() references must also stay inside this application's directory.
    for member in files:
        if not member.endswith(".css"):
            continue
        css_url = base + member.removeprefix(name + "/")
        css = archive.read(member).decode("utf-8-sig")
        for ref in re.findall(r'url\(\s*["\']?([^)"\']+)', css):
            parts = urlsplit(urljoin(css_url, ref.strip()))
            if parts.netloc != "demo.invalid" or parts.scheme != "http":
                continue
            path = unquote(parts.path)
            assert path.startswith(f"/{app}/") and path in served, f"Missing CSS asset {path}"
    print(f"Verified /{app}/ namespace and {len(refs)} local asset references.")


def main():
    verify_configuration()
    manifest = Path("apps/SHA256SUMS").read_text().splitlines()
    assert {line.split()[1] for line in manifest} == {name + ".zip" for name in SITES}
    for line in manifest:
        digest, filename = line.split()
        name = filename.removesuffix(".zip")
        app, port = SITES[name]
        assert re.fullmatch("[0-9a-f]{64}", digest), filename
        if len(sys.argv) == 1:
            # Exercise the same parser and namespace rules without accessing the network.
            fixture = io.BytesIO()
            with zipfile.ZipFile(fixture, "w") as z:
                z.writestr(name + "/index.html", '<link href="style.css"><img src="image.png"><script src="app.js"></script>')
                z.writestr(name + "/style.css", 'body{background:url(image.png)}')
                z.writestr(name + "/image.png", b"fixture")
                z.writestr(name + "/app.js", "")
            with zipfile.ZipFile(fixture) as archive:
                verify_archive(archive, name, app)
            print(f"Fixture passed for {app}. Real archive verification runs before PLAN and APPLY.")
        else:
            file = Path(sys.argv[1]) / filename
            if hashlib.sha256(file.read_bytes()).hexdigest() != digest:
                raise ValueError(f"SHA-256 mismatch: {filename}")
            with zipfile.ZipFile(file) as archive:
                verify_archive(archive, name, app)
            print(f"Verified SHA-256, ZIP integrity and {name} -> {app}:{port}")
    print("All checks passed.")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Run without Python optimization")
    main()
