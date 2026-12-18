"""Run locally with Python 3 and ipsw. Never execute IPA code."""
import collections, hashlib, json, pathlib, plistlib, re, subprocess, tempfile, zipfile
out=pathlib.Path(__file__).resolve().parent
projects=out.parents[1]/'projects'
ipa=projects/'Zeus-3.7.2-31.ipa'
def save(name,data):
    (out/name).write_text(data+'\n')
def run(*args):
    return subprocess.run(args,check=True,stdout=subprocess.PIPE).stdout.decode('utf8','replace')
with zipfile.ZipFile(ipa) as z, tempfile.TemporaryDirectory() as d:
    read=lambda f:z.read('Payload/Zeus.app/'+f)
    info=plistlib.loads(read('Info.plist'))
    exe=pathlib.Path(d)/'Zeus'
    exe.write_bytes(read('Zeus'))
    swift=run('ipsw','swift-dump',str(exe),'--demangle')
    objc=run('ipsw','class-dump',str(exe),'--demangle')
    save('Zeus.swift.txt',swift)
    save('Zeus.objc.txt',objc)
    lines=[ipa.name,hashlib.sha256(ipa.read_bytes()).hexdigest(),run('ipsw','version').strip()]
    lines += [k+' '+str(info.get(k)) for k in ['CFBundleIdentifier','CFBundleVersion','CFBundleShortVersionString','MinimumOSVersion','DTSDKName','UIBackgroundModes']]
    lines.append('App intents '+str(list(json.loads(read('Metadata.appintents/extract.actionsdata'))['actions'])))
    lines.append('Extensions '+str([n for n in z.namelist() if '.appex/' in n][:5]))
    keys=set()
    for n in sorted(z.namelist()):
        if n.endswith('/Localizable.strings'):
            labels=plistlib.loads(z.read(n))
            lines.append(n+' '+str(len(labels)))
            keys.update(labels)
    save('UI-keys.txt','\n'.join(sorted(keys)))
    lines.append(f'{len(keys)} unique localization keys')
types=re.findall(r'^(?:class|struct|enum) (\w+)\.(\w+)',swift,re.M)
lines.append(str(collections.Counter(m for m,t in types)))
zeus={t for m,t in types if m=='Zeus'}
save('Types.txt','\n'.join(sorted(zeus)))
save('States.txt','\n'.join(n+' = '+', '.join(re.findall(r'case (\w+)',b)) for n,b in re.findall(r'enum Zeus\.(\w+) \{([^}]+)',swift)))
groups={}
for project in ['SideStore','AltStore','LiveContainer','FlekDeck','feather','SideInstaller','ipadn','appwright']:
    names=set()
    count=0
    for f in (projects/project).rglob('*.swift'):
        if set(f.parts)&{'.build','Pods','DerivedData','.git','Carthage'} or f.is_symlink(): continue
        count+=1
        names.update(re.findall(r'^\s*(?:(?:public|private|open|final|internal|fileprivate|indirect|nonisolated|package)\s+)*(?:class|struct|enum|actor)\s+(\w+)',f.read_text(errors='ignore'),re.M))
    groups[project]=names
    lines.append(f'{project} {count} Swift files, {len(names)} names, {len(names&zeus)} shared with Zeus: '+', '.join(sorted(names&zeus)))
for a,b in [('SideStore','AltStore'),('FlekDeck','LiveContainer')]:
    lines.append(f'{a} and {b} common names {len(groups[a]&groups[b])}')
save('Inventory.txt','\n'.join(lines))
