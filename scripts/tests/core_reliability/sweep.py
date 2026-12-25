#!/usr/bin/env python3
"""Census of tracked first-party sources; optional per-file Swift front-end syntax pass."""
import argparse, collections, concurrent.futures, pathlib, subprocess, tempfile

ROOT=pathlib.Path(__file__).resolve().parents[3]
ROOTS={'AltStore','AltWidget','Shared','SideBackup','SideStore'}
EXT={'.swift','.h','.m','.mm','.c','.cc','.cpp'}
def inventory():
    tracked=subprocess.check_output(['git','ls-files','-z'],cwd=ROOT).decode().split('\0')
    return sorted(p for p in tracked if p.split('/')[0] in ROOTS and pathlib.Path(p).suffix in EXT)
def main():
    ap=argparse.ArgumentParser()
    ap.add_argument('--parse-swift',action='store_true')
    ap.add_argument('--manifest',type=pathlib.Path)
    args=ap.parse_args()
    paths=inventory()
    if not paths: raise SystemExit('No first-party source files found')
    counts=collections.Counter(p.split('/')[0] for p in paths)
    print('First-party source inventory:',len(paths),'files;',dict(sorted(counts.items())),flush=True)
    if args.manifest:
        args.manifest.write_text('\n'.join(paths)+'\n')
    if not args.parse_swift: return
    swift=[p for p in paths if p.endswith('.swift')]
    def check(p):
        return (p,subprocess.run(['swiftc','-frontend','-parse',p],cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True))
    failed=[]
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        for path,result in pool.map(check,swift):
            if result.returncode: failed.append((path,result.stdout))
    for p,log in failed: print('FAIL',p,log,flush=True)
    print('Swift syntax:',len(swift)-len(failed),'passed of',len(swift),'; not a typecheck or runtime test.')
    raise SystemExit(1 if failed else 0)
if __name__=='__main__': main()
