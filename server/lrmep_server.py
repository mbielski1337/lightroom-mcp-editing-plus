import os
import sys

if sys.version_info < (3, 9):
    sys.stderr.write("lightroom-mcp-editing-plus: Python 3.9 or newer is required\n")
    sys.exit(2)

_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

from lrmep import VERSION
from lrmep import files
from lrmep.bridge import PluginBridge
from lrmep.config import ConfigError, load_config
from lrmep.jsonrpc import StdioServer
from lrmep.logutil import setup_logging
from lrmep.tools import ToolRunner


def main() -> int:
    try:
        config = load_config(os.environ)
    except ConfigError as exc:
        sys.stderr.write("lightroom-mcp-editing-plus: invalid %s: %s\n" % (exc.name, exc.reason))
        return 2
    try:
        files.ensure_dirs(config)
    except files.DataDirError as exc:
        sys.stderr.write("lightroom-mcp-editing-plus: %s\n" % exc)
        return 2
    logger = setup_logging(config)
    logger.info(
        "server start version=%s python=%d.%d.%d ports=%d/%d",
        VERSION,
        sys.version_info[0],
        sys.version_info[1],
        sys.version_info[2],
        config.request_port,
        config.response_port,
    )
    files.sweep(config)
    bridge = PluginBridge(config, logger)
    runner = ToolRunner(config, bridge, logger)
    return StdioServer(runner, logger).run()


if __name__ == "__main__":
    sys.exit(main())
