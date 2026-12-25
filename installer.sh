#!/bin/sh
# TiviEPG installer - Design & development by OpesBoy
# wget -qO /tmp/tiviepg-installer.sh https://raw.githubusercontent.com/opesboy/TiviEPG/main/installer.sh && /bin/sh /tmp/tiviepg-installer.sh --online
# sh installer.sh --local                 install the adjacent release
# sh installer.sh --local --check --ipk   verify without installation
# sh installer.sh --local --check --deb   verify without installation
set -eu
PY=''
for candidate in python3 python2.7 python2 python2.6 python; do
    if command -v "$candidate" >/dev/null 2>&1 &&
       "$candidate" -E -B -c 'import sys,json,hashlib;sys.exit(sys.version_info[:2]<(2,6))' >/dev/null 2>&1; then
        PY="$candidate"
        break
    fi
done
[ -n "$PY" ] || { echo "Python with json and hashlib is required." >&2; exit 1; }
HERE=''
case "$0" in
    sh|*/sh|ash|*/ash|dash|*/dash|bash|*/bash|-*) ;;
    *) if [ -f "$0" ]; then HERE=$(CDPATH='' cd -P "$(dirname "$0")" && pwd); fi ;;
esac
cd /
exec "$PY" -E -B - "$HERE" "$@" <<'PY_INSTALL'
from __future__ import print_function
import base64, hashlib, json, os, re, shutil, subprocess, sys, tempfile

BASE = 'https://raw.githubusercontent.com/opesboy/TiviEPG/main/'
API = 'https://api.github.com/repos/opesboy/TiviEPG/contents/update.json?ref=main'
PKG = 'enigma2-plugin-extensions-tiviepg'
MIN_REVISION = 23
MAX_PACKAGE = 32 * 1024 * 1024
MAX_JSON = 65536
HERE = sys.argv[1]
ARGS = set(sys.argv[2:])

def tool(name):
    for prefix in os.environ.get('PATH', '/usr/sbin:/usr/bin:/sbin:/bin').split(os.pathsep):
        path = os.path.join(prefix, name)
        if os.path.isabs(path) and os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return None

def run_output(command):
    p = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    out, unused = p.communicate()
    return p.returncode, out.decode('utf-8', 'replace')

def manager(checking):
    if checking and '--ipk' in ARGS:
        return None, 'ipk'
    if checking and '--deb' in ARGS:
        return None, 'deb'
    opkg, dpkg = tool('opkg'), tool('dpkg')
    opkg_db = any(os.path.isfile(path) for path in (
        '/var/lib/opkg/status', '/usr/lib/opkg/status', '/var/opkg/status'))
    if dpkg and os.path.isfile('/var/lib/dpkg/status') and not opkg_db:
        return dpkg, 'deb'
    if opkg:
        return opkg, 'ipk'
    if dpkg:
        return dpkg, 'deb'
    raise RuntimeError('No package manager (opkg / dpkg) found.')

def https_download(url, path, limit, api=False):
    # Legacy images may have older Python TLS; try verified curl, then the
    # verified Python SSL implementation, then GNU Wget with certificate checks.
    # Never accept an unverified HTTPS connection for a root package install.
    errors = []
    curl = tool('curl')
    if curl:
        cmd = [curl, '-fLsS', '--connect-timeout', '20', '--max-time', '180',
               '--proto', '=https', '--proto-redir', '=https',
               '--max-filesize', str(limit), '-o', path]
        if api:
            cmd += ['-H', 'Accept: application/vnd.github.raw']
        result, unused = run_output(cmd + [url])
        if result == 0 and os.path.isfile(path) and 0 < os.path.getsize(path) <= limit:
            return
        errors.append('curl')
    try:
        import ssl
        try:
            from urllib.request import build_opener, HTTPSHandler, HTTPRedirectHandler, Request
        except ImportError:
            from urllib2 import build_opener, HTTPSHandler, HTTPRedirectHandler, Request
        if not hasattr(ssl, 'create_default_context'):
            raise RuntimeError('No verified Python TLS context')
        class NoRedirect(HTTPRedirectHandler):
            def redirect_request(self, *a, **kw):
                raise IOError('Unexpected redirect')
        ctx = ssl.create_default_context()
        for ca in ('/etc/ssl/certs/ca-certificates.crt', '/etc/ssl/cert.pem',
                   '/etc/pki/tls/certs/ca-bundle.crt'):
            if os.path.isfile(ca):
                ctx.load_verify_locations(cafile=ca)
                break
        headers = {'User-Agent': 'TiviEPG-installer/1.0.23', 'Cache-Control': 'no-cache'}
        if api:
            headers['Accept'] = 'application/vnd.github.raw'
        response = build_opener(NoRedirect(), HTTPSHandler(context=ctx)).open(
            Request(str(url), headers=headers), timeout=60)
        try:
            total = 0
            with open(path, 'wb') as f:
                while True:
                    chunk = response.read(65536)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > limit:
                        raise ValueError('Download is too large')
                    f.write(chunk)
            if total:
                return
        finally:
            response.close()
    except Exception:
        errors.append('Python HTTPS')
    wget = tool('wget')
    if wget:
        rc, output = run_output([wget, '--version'])
        if rc == 0 and 'GNU Wget' in output:
            cmd = [wget, '--https-only', '--max-redirect=0', '--timeout=60',
                   '--tries=2', '-q', '-O', path]
            if api:
                cmd += ['--header=Accept: application/vnd.github.raw']
            rc, unused = run_output(cmd + [url])
            if rc == 0 and os.path.isfile(path) and 0 < os.path.getsize(path) <= limit:
                return
            errors.append('GNU Wget')
    raise IOError('Verified HTTPS download failed (%s). Check the date, CA certificates, internet, or use the full ZIP locally.' % ', '.join(errors))

def parse_manifest(path, ext):
    with open(path, 'rb') as f:
        raw = f.read(MAX_JSON + 1)
    if not raw or len(raw) > MAX_JSON:
        raise ValueError('Invalid manifest size.')
    m = json.loads(raw.decode('utf-8-sig'))
    # GitHub API might return a Base64 contents envelope instead of raw JSON.
    if m.get('encoding') == 'base64' and m.get('name') == 'update.json':
        raw = base64.b64decode(m['content'])
        if len(raw) > MAX_JSON:
            raise ValueError('Invalid manifest size.')
        m = json.loads(raw.decode('utf-8-sig'))
    ver = m.get('version', '')
    rev = m.get('revision')
    if m.get('name') != 'TiviEPG' or isinstance(rev, bool) or not isinstance(rev, int) or rev < MIN_REVISION:
        raise ValueError('Stale or invalid update.json (requires revision 23 or later).')
    if not re.match(r'^[0-9]+\.[0-9]+\.[0-9]+\Z', ver):
        raise ValueError('Invalid version.')
    filename = '%s_%s_all.%s' % (PKG, ver, ext)
    entry = m['packages'][ext]
    if entry.get('url') != BASE + filename:
        raise ValueError('Unexpected package URL.')
    sha = entry.get('sha256', '').lower()
    if not re.match(r'^[a-f0-9]{64}\Z', sha):
        raise ValueError('SHA-256 missing or invalid; installation cancelled.')
    size = entry.get('size')
    if size is not None and (isinstance(size, bool) or not isinstance(size, int) or not 0 < size <= MAX_PACKAGE):
        raise ValueError('Invalid package size.')
    return ver, filename, sha, size

def verify(path, expected_sha, expected_size):
    digest = hashlib.sha256()
    total = 0
    with open(path, 'rb') as f:
        if f.read(8) != b'!<arch>\n':
            raise ValueError('Invalid package format.')
        f.seek(0)
        while True:
            block = f.read(65536)
            if not block:
                break
            total += len(block)
            if total > MAX_PACKAGE:
                raise ValueError('Package too large.')
            digest.update(block)
    if not total or (expected_size is not None and total != expected_size) or digest.hexdigest() != expected_sha:
        raise ValueError('Size or SHA-256 mismatch; installation cancelled.')
    return total

def installed_version(pm, ext):
    if ext == 'ipk':
        command = [pm, 'status', PKG]
    else:
        command = [pm, '-s', PKG]
    rc, output = run_output(command)
    if rc != 0:
        return ''
    # Only consider a fully installed package. Config-files/unpacked is not success.
    for stanza in re.split(r'\n\s*\n', output):
        fields = {}
        for line in stanza.splitlines():
            match = re.match(r'^([A-Za-z-]+):\s*(.*)$', line)
            if match:
                fields[match.group(1)] = match.group(2)
        if fields.get('Package') == PKG and fields.get('Status', '').split()[-1:] == ['installed']:
            return fields.get('Version', '')
    return ''

def number_version(value):
    m = re.match(r'^(?:[0-9]+:)?([0-9]+)\.([0-9]+)\.([0-9]+)', value)
    return tuple(int(x) for x in m.groups()) if m else None

def install(pm, ext, path, ver, allow_downgrade):
    current = installed_version(pm, ext)
    if current and not allow_downgrade:
        old, new = number_version(current), number_version(ver)
        if old is None or old > new:
            raise RuntimeError('Installed version %s is newer or unknown. Downgrade cancelled.' % current)
    if ext == 'ipk':
        command = [pm, 'install', '--force-reinstall']
        if allow_downgrade:
            command.append('--force-downgrade')
        if subprocess.call(command + [path]) != 0:
            raise RuntimeError('opkg installation failed.')
    else:
        command = [pm, '--force-downgrade' if allow_downgrade else '--refuse-downgrade', '-i', path]
        if subprocess.call(command) != 0:
            apt = tool('apt-get')
            if not apt or subprocess.call([apt, '-f', '-y', 'install']) != 0:
                raise RuntimeError('dpkg installation or dependency repair failed.')
            # apt-get -f can REMOVE the unsuccessful package. Recheck and retry.
            if installed_version(pm, ext) != ver and subprocess.call(command) != 0:
                raise RuntimeError('dpkg retry failed after dependency repair.')
    actual = installed_version(pm, ext)
    if actual != ver:
        raise RuntimeError('Installation not confirmed: expected %s, found %s.' % (ver, actual or 'not installed'))
    return actual

def schedule_restart():
    # Request a graceful restart from a detached process only after verification.
    # On systems without a recognised launcher, SIGTERM is the fallback (not SIGKILL).
    command = r'''sleep 3
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    if systemctl restart enigma2.service; then exit 0; fi
fi
if [ -x /etc/init.d/enigma2 ]; then
    if /etc/init.d/enigma2 restart; then exit 0; fi
fi
if command -v killall >/dev/null 2>&1; then
    killall -TERM enigma2
fi'''
    with open(os.devnull, 'r+b') as null:
        subprocess.Popen(['/bin/sh', '-c', command], stdin=null, stdout=null,
                         stderr=null, close_fds=True, preexec_fn=os.setsid)

def main():
    allowed = set(['--local','--online','--check','--ipk','--deb','--no-restart','--allow-downgrade'])
    checking = '--check' in ARGS
    if (ARGS - allowed or ('--local' in ARGS and '--online' in ARGS) or
            ('--ipk' in ARGS and '--deb' in ARGS) or
            (not checking and ARGS.intersection(['--ipk','--deb']))):
        raise ValueError('Usage: sh installer.sh [--local|--online] [--check [--ipk|--deb]] [--no-restart] [--allow-downgrade]')
    if not checking and os.geteuid() != 0:
        raise RuntimeError('Run installation as root.')
    pm, ext = manager(checking)
    manifest = os.path.join(HERE, 'update.json')
    local = '--local' in ARGS or ('--online' not in ARGS and HERE and os.path.isfile(manifest))
    stage = tempfile.mkdtemp(prefix='tiviepg-install-', dir='/tmp')
    try:
        if local:
            if not HERE:
                raise ValueError('Run --local from a saved installer file.')
            ver, filename, sha, size = parse_manifest(manifest, ext)
            path = os.path.join(stage, filename)
            shutil.copyfile(os.path.join(HERE, filename), path)
        else:
            manifest = os.path.join(stage, 'update.json')
            try:
                https_download(API, manifest, MAX_JSON, api=True)
                ver, filename, sha, size = parse_manifest(manifest, ext)
            except Exception:
                https_download(BASE + 'update.json', manifest, MAX_JSON)
                ver, filename, sha, size = parse_manifest(manifest, ext)
            path = os.path.join(stage, filename)
            https_download(BASE + filename, path, MAX_PACKAGE)
        print('==============================================')
        print(' TiviEPG %s | OpesBoy | %s | %s' % (ver, ext.upper(), 'Local' if local else 'GitHub'))
        print('==============================================')
        total = verify(path, sha, size)
        print('SHA-256 verified. Package: %s (%d bytes)' % (filename, total))
        if checking:
            print('Check completed. No installation performed.')
            return
        sys.stdout.flush()
        install(pm, ext, path, ver, '--allow-downgrade' in ARGS)
        print('TiviEPG %s installed and verified.' % ver)
        if '--no-restart' in ARGS:
            print('Restart the Enigma2 GUI manually when ready.')
        else:
            try:
                schedule_restart()
                print('Graceful GUI restart requested in 3 seconds.')
            except Exception as err:
                print('Installed successfully. Restart the GUI manually: %s' % err)
    finally:
        shutil.rmtree(stage, ignore_errors=True)

if __name__ == '__main__':
    try:
        main()
    except Exception as err:
        sys.stderr.write('TiviEPG: %s\n' % err)
        sys.exit(1)
PY_INSTALL
