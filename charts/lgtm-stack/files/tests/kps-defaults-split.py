import os
import re
import sys


def main(rendered_path, out_dir):
    with open(rendered_path, encoding="utf-8") as fh:
        text = fh.read()
    files = alerts = 0
    for i, doc in enumerate(re.split(r"(?m)^---\s*$", text)):
        if not re.search(r"(?m)^kind:\s*PrometheusRule\s*$", doc):
            continue
        with open(os.path.join(out_dir, "rule-%03d.yaml" % i), "w", encoding="utf-8") as out:
            out.write(doc)
        files += 1
        alerts += len(re.findall(r"(?m)^\s*-\s+alert:", doc))
    print("PrometheusRule files: %d, '- alert:' entries: %d" % (files, alerts))
    if files == 0:
        sys.exit("no PrometheusRule documents rendered")


main(sys.argv[1], sys.argv[2])
