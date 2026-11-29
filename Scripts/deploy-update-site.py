#!/usr/bin/env python3
"""Deploy public website/update-feed support without changing a published release."""
import importlib.util
import subprocess
import tempfile
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('publisher', ROOT/'Scripts/publish-release.py')
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)
stage = '/tmp/fr-website-'+uuid.uuid4().hex
subprocess.run(publisher.SSH+['mkdir -m 700 '+stage],check=True)
subprocess.run(publisher.SCP+['-r',str(ROOT/'Site')+'/.','facetime-origin:'+stage+'/'],check=True)
commit = r'''
from pathlib import Path
import os, shutil, sys
stage=Path(sys.argv[1]); root=Path('/opt/sites/facetimerecorder')
if stage.parent!=Path('/tmp') or not stage.name.startswith('fr-website-'): raise ValueError('Invalid staging path')
# Preserve current release.json, downloads and any nonempty published appcast.
paths=['index.html','assets/site.js','assets/site.css']
feed=root/'updates/appcast.xml'
if not feed.exists(): paths.append('updates/appcast.xml')
for name in paths:
 source=stage/name; target=root/name
 target.parent.mkdir(mode=0o755,parents=True,exist_ok=True)
 temp=target.with_name('.'+target.name+'.deploying')
 shutil.copyfile(source,temp); temp.chmod(0o644)
 with temp.open('rb') as f: os.fsync(f.fileno())
 os.replace(temp,target)
shutil.rmtree(stage)
print('Website support deployed. Existing release/downloads preserved.')
'''
subprocess.run(publisher.SSH+['python3 - '+stage],input=commit,text=True,check=True)
