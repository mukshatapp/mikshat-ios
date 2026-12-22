import argparse
import sys

from .api import serve
from .common import Unavailable, read_json
from .pipeline import publish, run
from .raster_masks import convert


def main():
    parser = argparse.ArgumentParser(description="Mikshat bounded observation service")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("serve", help="Serve an already generated snapshot; makes no CDSE requests")
    worker = sub.add_parser("process", help="Run a bounded real-imagery job; consumes CDSE quota")
    worker.add_argument("--job", required=True)
    worker.add_argument("--output", required=True)
    mask = sub.add_parser("mask-raster", help="Convert actual classified raster classes and no-data coverage")
    mask.add_argument("--source", required=True)
    mask.add_argument("--bbox", required=True, type=lambda s: [float(v) for v in s.split(",")])
    mask.add_argument("--classes", required=True, type=lambda s: [int(v) for v in s.split(",")])
    mask.add_argument("--nodata-values", default=[], type=lambda s: [int(v) for v in s.split(",")],
                      help="Additional no-data class codes from the source product's published legend")
    mask.add_argument("--output", required=True)
    args = parser.parse_args()
    try:
        if args.command == "serve":
            serve()
        elif args.command == "mask-raster":
            convert(args.source, args.bbox, args.classes, args.output, nodata_values=args.nodata_values)
        else:
            publish(run(read_json(args.job)), args.output)
            print("Published complete observation snapshot")
    except (Unavailable, OSError, KeyError, TypeError, ValueError) as exc:
        print("Observation service unavailable: " + str(exc), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
