"""Static Windows-safe Xcode/NSE checks; does not replace an Xcode build."""
from __future__ import annotations

import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]


def parse_project(text: str):
    tokens = re.findall(r'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\])*"|[{}()=;,]|[^\s{}()=;,]+', text, re.S)
    tokens = [t for t in tokens if not t.startswith(('/*', '//'))]
    position = 0

    def take():
        nonlocal position
        token = tokens[position]
        position += 1
        return token

    def expect(value):
        assert take() == value, (position, value)

    def value():
        token = take()
        if token == '{':
            result = {}
            while tokens[position] != '}':
                key = take()
                if key.startswith('"'):
                    key = json.loads(key)
                assert key not in result, f'Duplicate project key: {key}'
                expect('=')
                result[key] = value()
                expect(';')
            expect('}')
            return result
        if token == '(':
            result = []
            while tokens[position] != ')':
                result.append(value())
                if tokens[position] != ')':
                    expect(',')
            expect(')')
            return result
        return json.loads(token) if token.startswith('"') else token

    result = value()
    assert position == len(tokens), 'Unparsed Xcode project tokens'
    return result


def checked_plist(path):
    import plistlib
    data = path.read_bytes()
    root = ET.fromstring(data)
    for dictionary in root.iter('dict'):
        children = list(dictionary)
        assert len(children) % 2 == 0, f'Unpaired plist element in {path}'
        keys = []
        for index in range(0, len(children), 2):
            assert children[index].tag == 'key', f'Expected plist key in {path}'
            keys.append(children[index].text)
        assert len(keys) == len(set(keys)), f'Duplicate plist key in {path}'
    return plistlib.loads(data)


def main():
    ios = ROOT / 'ios'
    project = parse_project((ios / 'Runner.xcodeproj/project.pbxproj').read_text(encoding='utf-8'))
    objects = project['objects']
    references = set()

    def walk(value):
        if isinstance(value, dict):
            for child in value.values():
                walk(child)
        elif isinstance(value, list):
            for child in value:
                walk(child)
        elif re.fullmatch(r'[A-F0-9]{24}', value):
            references.add(value)
    walk(project)
    assert not references.difference(objects), f'Dangling Xcode references: {references.difference(objects)}'
    targets = {o['name']: o for o in objects.values() if o.get('isa') == 'PBXNativeTarget'}
    runner, extension = targets['Runner'], targets['NotificationService']
    assert extension['productType'] == 'com.apple.product-type.app-extension'
    extension_id = next(key for key, obj in objects.items() if obj is extension)
    assert any(objects[d]['target'] == extension_id for d in runner['dependencies'])
    assert any(objects[p].get('dstSubfolderSpec') == '13' and
               any(objects[f]['fileRef'] == extension['productReference'] for f in objects[p]['files'])
               for p in runner['buildPhases'])
    source_sets = {}
    for name in ['Runner', 'NotificationService']:
        target = targets[name]
        phases = [objects[p] for p in target['buildPhases']]
        source_sets[name] = {objects[objects[f]['fileRef']]['path'] for p in phases
                            if p['isa'] == 'PBXSourcesBuildPhase' for f in p['files']}
        configs = objects[target['buildConfigurationList']]['buildConfigurations']
        assert len(configs) == 3
        for config in configs:
            settings = objects[config]['buildSettings']
            assert 'CODE_SIGN_ENTITLEMENTS' in settings
            if name == 'NotificationService':
                assert settings['APPLICATION_EXTENSION_API_ONLY'] == 'YES'
                assert settings['SKIP_INSTALL'] == 'YES'
                assert settings['IPHONEOS_DEPLOYMENT_TARGET'] == '15.0'
    shared = {'NotificationKeyStore.swift', 'NotificationPreviewDecoder.swift'}
    assert shared.issubset(source_sets['Runner']) and shared.issubset(source_sets['NotificationService'])
    assert 'NotificationKeysPlugin.swift' in source_sets['Runner']
    assert 'NotificationService.swift' in source_sets['NotificationService']
    for path in ios.rglob('*.plist'):
        if 'ephemeral' not in path.parts:
            checked_plist(path)
    app_entitlements = checked_plist(ios / 'Runner/Runner.entitlements')
    ext_entitlements = checked_plist(ios / 'NotificationService/NotificationService.entitlements')
    group = '$(AppIdentifierPrefix)dev.veil.veil.notifications'
    assert group in app_entitlements['keychain-access-groups']
    assert group in ext_entitlements['keychain-access-groups']
    assert app_entitlements['keychain-access-groups'][0] == '$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)'
    for path in ['Runner/Info.plist', 'NotificationService/Info.plist']:
        assert checked_plist(ios / path)['VeilNotificationAccessGroup'] == group
    extension_info = checked_plist(ios / 'NotificationService/Info.plist')
    assert extension_info['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.usernotifications.service'
    print('PASS: Xcode project parses, references resolve, extension embeds/builds as a dependency,')
    print('shared sources and three configurations exist, plists are paired/unique, keychain groups match.')
    print('Static checks only: macOS signing, Swift compilation, and device push delivery remain unverified.')


if __name__ == '__main__':
    main()
