"""Run from the repository root. Requires only Python 3.10+."""
import hashlib
import ipaddress
import pathlib
import re
import sys
import tempfile
import urllib.request
import zipfile

Path = pathlib.Path
tf = '\n'.join(p.read_text() for p in Path('infra').glob('*.tf'))
flat = re.sub(r'\s+', '', tf)
assert not re.search('aws_route53|azurerm_(private_)?dns_', tf)
for field in ('associate_public_ip_address', 'publicly_accessible',
              'public_data_endpoint_enabled', 'map_public_ip_on_launch'):
    assert field + '=false' in flat
assert 'ip_addresses=var.backends' in flat
assert 'setproduct(keys(local.apps),["web0","web1"])' in flat
networks = [ipaddress.ip_network(f'10.{i}.0.0/16') for i in (10,20,30)]
assert all(str(net) in tf for net in networks)
bootstrap = Path('apps/install.ps1').read_text()
manifest = Path('apps/SHA256SUMS').read_text()
assert len(manifest.splitlines()) == 3
for line in manifest.splitlines():
    digest, name = line.split()
    site = name[:-4]
    port = {'2165_neon_carbon':8441,'2162_stackcraft':8442,'2164_compass':8443}[site]
    assert f"'{site}'={port}" in bootstrap
    assert f'app{port-8440}={port}' in flat
    with tempfile.TemporaryDirectory() as tmp:
        if len(sys.argv)>1:
            file = Path(sys.argv[1])/name
        else:
            file = Path(tmp)/name
            urllib.request.urlretrieve('https://www.tooplate.com/zip-templates/'+name, file)
        assert hashlib.sha256(file.read_bytes()).hexdigest()==digest
        with zipfile.ZipFile(file) as archive:
            assert archive.testzip() is None
            assert len(archive.read(site+'/index.html'))>500
            for member in archive.namelist():
                assert member.startswith(site+'/') and '..' not in member and '\\' not in member
        print('Verified', site, port)
print('Static checks passed')
