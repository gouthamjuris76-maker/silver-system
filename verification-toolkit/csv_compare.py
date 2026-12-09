#!/usr/bin/env python3
"""
Code Secure Escrow - Production Match comparison                     version 1.0

Compares a PRODUCTION manifest (from csv_fingerprint.sh run on the production
server) with a REFERENCE manifest (the same script run on the escrow deposit,
or on the artefacts CSV rebuilt from the escrow deposit).

Rules
  FAIL  - a file running in production is missing from escrow
  FAIL  - a file exists in both but its SHA-256 differs
  INFO  - a file is in escrow but not deployed (tests, docs, CI files): expected
  AGREED - paths listed in the agreed-exceptions file (environment-specific
           files such as config/database.yml) are reported, never failed

Usage
  csv_compare.py --production prod.txt --reference escrow.txt \
                 [--exceptions agreed.txt] [--report report.txt]
Exit code 0 = MATCH, 1 = MISMATCH, 2 = usage error
"""
import argparse, fnmatch, hashlib, sys


def load(path):
    meta, files = {}, {}
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if line.startswith("#"):
                if ":" in line:
                    k, v = line[1:].split(":", 1)
                    meta[k.strip()] = v.strip()
                continue
            if not line.strip():
                continue
            digest, rel = line.split("  ", 1)
            files[rel[2:] if rel.startswith("./") else rel] = digest
    return meta, files


def load_patterns(path):
    if not path:
        return []
    with open(path, encoding="utf-8") as fh:
        return [l.strip() for l in fh if l.strip() and not l.startswith("#")]


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--production", required=True)
    ap.add_argument("--reference", required=True)
    ap.add_argument("--exceptions")
    ap.add_argument("--report")
    a = ap.parse_args()

    pmeta, prod = load(a.production)
    rmeta, ref = load(a.reference)
    agreed = load_patterns(a.exceptions)
    is_agreed = lambda p: any(fnmatch.fnmatch(p, pat) for pat in agreed)

    matched, differ, prod_only, ref_only, agreed_hits = [], [], [], [], []
    for p in sorted(set(prod) | set(ref)):
        if is_agreed(p):
            agreed_hits.append(p)
        elif p in prod and p in ref:
            (matched if prod[p] == ref[p] else differ).append(p)
        elif p in prod:
            prod_only.append(p)
        else:
            ref_only.append(p)

    verdict = "MATCH" if not differ and not prod_only else "MISMATCH"
    deployed = len(prod) - sum(1 for p in prod if is_agreed(p))

    out = []
    w = out.append
    w("CODE SECURE ESCROW - PRODUCTION MATCH REPORT v1.0")
    w("=" * 66)
    w(f"Component            : {pmeta.get('component', '?')}")
    w(f"Production host      : {pmeta.get('host', '?')}  ({pmeta.get('app_dir', '?')})")
    w(f"Production captured  : {pmeta.get('utc_time', '?')}  by {pmeta.get('run_by', '?')}")
    w(f"Production manifest  : {sha256_file(a.production)}")
    w(f"Reference manifest   : {sha256_file(a.reference)}")
    w(f"Reference source     : {rmeta.get('app_dir', '?')}  ({rmeta.get('utc_time', '?')})")
    w("")
    w(f"VERDICT              : {verdict}")
    w(f"Deployed files checked             : {deployed}")
    w(f"  matched escrow exactly           : {len(matched)}")
    w(f"  DIFFERENT from escrow   (fail)   : {len(differ)}")
    w(f"  MISSING from escrow     (fail)   : {len(prod_only)}")
    w(f"Agreed environment-specific files  : {len(agreed_hits)}")
    w(f"In escrow but not deployed (info)  : {len(ref_only)}")
    for title, items in (("DIFFERENT FROM ESCROW", differ), ("IN PRODUCTION BUT MISSING FROM ESCROW", prod_only),
                         ("AGREED ENVIRONMENT-SPECIFIC FILES (not compared)", agreed_hits),
                         ("IN ESCROW BUT NOT DEPLOYED (information only)", ref_only)):
        if items:
            w("")
            w(title)
            w("-" * len(title))
            for p in items[:500]:
                w(f"  {p}")
            if len(items) > 500:
                w(f"  ... and {len(items) - 500} more")
    w("")
    w("Runtime versions recorded on the production server:")
    for k in ("ruby", "bundler", "node", "python", "dotnet", "passenger", "nginx", "redis", "postgres"):
        if k in pmeta:
            w(f"  {k:<10}: {pmeta[k]}")
    text = "\n".join(out) + "\n"
    if a.report:
        with open(a.report, "w", encoding="utf-8") as fh:
            fh.write(text)
    sys.stdout.write(text)
    return 0 if verdict == "MATCH" else 1


if __name__ == "__main__":
    sys.exit(main())
