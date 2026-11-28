#!/usr/bin/env python3
"""Write the Google build defines JSON for --dart-define-from-file.

Every build gets the public identifiers (Project ID, Picker API key and app
ID). Desktop builds (--desktop) also compile in the Google Desktop OAuth
client, as Android binds its client to the package: client ID from a
repository variable, client secret from a repository secret. Google treats an
installed-app client secret as non-confidential (PKCE protects the flow), but
it still never enters Git or logs. Release desktop builds require the client;
check builds without it fall back to the runtime JSON import.
"""
import argparse
import json
import os
from pathlib import Path
import re
import sys

PROJECT_ID = re.compile(r'^[a-z][a-z0-9-]{4,61}[a-z0-9]$')
DESKTOP_CLIENT_ID = re.compile(r'^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$')
DESKTOP_CLIENT_SECRET = re.compile(r'^[\x21-\x7e]{1,512}$')
# Fork pull requests do not receive repository variables; check builds then
# use this syntactically valid placeholder. Release builds never do.
PLACEHOLDER = 'antirkn-ci-placeholder'
OPTIONAL = ('ANTIRKN_GOOGLE_PICKER_API_KEY', 'ANTIRKN_GOOGLE_PICKER_APP_ID')
DESKTOP = ('ANTIRKN_GOOGLE_DESKTOP_CLIENT_ID', 'ANTIRKN_GOOGLE_DESKTOP_CLIENT_SECRET')


def defines(environ, allow_placeholder, desktop=False):
    project = environ.get('ANTIRKN_GOOGLE_PROJECT_ID', '').strip()
    if not project and allow_placeholder:
        project = PLACEHOLDER
    if not PROJECT_ID.match(project):
        raise ValueError('ANTIRKN_GOOGLE_PROJECT_ID is missing or invalid')
    result = {'ANTIRKN_GOOGLE_PROJECT_ID': project}
    for name in OPTIONAL:
        value = environ.get(name, '').strip()
        if value:
            if not re.match(r'^[A-Za-z0-9_-]{1,200}$', value):
                raise ValueError('%s has unexpected characters' % name)
            result[name] = value
    if desktop:
        client_id, secret = (environ.get(name, '').strip() for name in DESKTOP)
        if client_id or secret or not allow_placeholder:
            # The values are never echoed: only which one is wrong.
            if not DESKTOP_CLIENT_ID.match(client_id):
                raise ValueError('ANTIRKN_GOOGLE_DESKTOP_CLIENT_ID is missing or invalid')
            if not DESKTOP_CLIENT_SECRET.match(secret):
                raise ValueError('ANTIRKN_GOOGLE_DESKTOP_CLIENT_SECRET is missing or invalid')
            if project == PLACEHOLDER:
                raise ValueError('the desktop client needs the real ANTIRKN_GOOGLE_PROJECT_ID')
            result.update(zip(DESKTOP, (client_id, secret)))
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--allow-placeholder', action='store_true')
    parser.add_argument('--desktop', action='store_true', help='compile in the Desktop OAuth client')
    options = parser.parse_args(argv)
    try:
        values = defines(os.environ, options.allow_placeholder, options.desktop)
    except ValueError as error:
        print('::error::google_defines: %s' % error)
        return 1
    options.out.parent.mkdir(parents=True, exist_ok=True)
    descriptor = os.open(str(options.out), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, 'w', encoding='utf-8') as handle:
        handle.write(json.dumps(values, indent=2, sort_keys=True) + '\n')
    print('google_defines: wrote %s (%s)' % (options.out, ', '.join(sorted(values))))
    return 0


if __name__ == '__main__':
    sys.exit(main())
