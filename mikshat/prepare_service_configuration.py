"""Package mobile configuration without logging credentials.

Only dedicated restricted iOS keys belong in the public app bundle. Server
keys and Copernicus OAuth secrets are not read by this module.
"""

import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import tempfile
from urllib.parse import urlsplit

GOOGLE_VARIABLE = "MIKSHAT_GOOGLE_IOS_API_KEY"
OBSERVATIONS_VARIABLE = "MIKSHAT_OBSERVATION_FEED_URL"
GOOGLE_FIELD = "MikshatGoogleMapsAPIKey"
OBSERVATIONS_FIELD = "MikshatObservationFeedURL"


class ConfigurationError(ValueError):
    pass


def configured_value(environment, name):
    value = environment.get(name, "")
    if not isinstance(value, str):
        raise ConfigurationError(name + " must contain text")
    value = value.strip()
    if any(marker in value for marker in ("$(", "${", "<", ">")):
        raise ConfigurationError(name + " contains an unresolved value")
    return value


def configuration(environment, *, require_google=False, require_observations=False):
    result = {}
    key = configured_value(environment, GOOGLE_VARIABLE)
    if key:
        if re.fullmatch(r"[A-Za-z0-9_-]+", key) is None:
            raise ConfigurationError(GOOGLE_VARIABLE + " has unsupported characters")
        result[GOOGLE_FIELD] = key
    elif require_google:
        raise ConfigurationError(GOOGLE_VARIABLE + " is required")
    endpoint = configured_value(environment, OBSERVATIONS_VARIABLE)
    if endpoint:
        try:
            parts = urlsplit(endpoint)
            valid = (parts.scheme == "https" and bool(parts.hostname) and parts.username is None
                     and parts.password is None and not parts.query and not parts.fragment
                     and not any(character.isspace() for character in endpoint))
            parts.port
        except ValueError:
            valid = False
        if not valid:
            raise ConfigurationError(OBSERVATIONS_VARIABLE + " must be HTTPS without credentials, query or fragment")
        result[OBSERVATIONS_FIELD] = endpoint
    elif require_observations:
        raise ConfigurationError(OBSERVATIONS_VARIABLE + " is required")
    return result


def write_configuration(path, values, temporary_directory=None, *, temporary_file=None):
    path = Path(path)
    if temporary_directory is not None and temporary_file is not None:
        raise ConfigurationError("Choose a temporary file or directory, not both")
    declared = Path(temporary_file) if temporary_file is not None else None
    if declared is not None and declared.resolve() == path.resolve():
        raise ConfigurationError("Temporary file must differ from the configuration output")
    if declared is not None and declared.is_symlink():
        raise ConfigurationError("Temporary file must not be a symbolic link")
    if not path.parent.is_dir():
        path.parent.mkdir(parents=True, exist_ok=True)
    scratch = declared.parent if declared is not None else (
        Path(temporary_directory) if temporary_directory is not None else path.parent)
    if not scratch.is_dir():
        scratch.mkdir(parents=True, exist_ok=True)
    temporary = declared
    try:
        if declared is not None:
            # Xcode's sandbox can authorize this exact staging leaf as an
            # output, without guessing that a not-yet-created path is a directory.
            declared.unlink(missing_ok=True)
            with declared.open("xb") as stream:
                plistlib.dump(values, stream, fmt=plistlib.FMT_BINARY)
        else:
            with tempfile.NamedTemporaryFile(dir=scratch, prefix=".mikshat-services-", delete=False) as stream:
                temporary = Path(stream.name)
                plistlib.dump(values, stream, fmt=plistlib.FMT_BINARY)
        # These are public mobile-client fields, not server credentials.
        # Match standard readable app-resource permissions after installation.
        temporary.chmod(0o644)
        os.replace(temporary, path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def main(argv=None, *, environment=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    staging = parser.add_mutually_exclusive_group()
    staging.add_argument("--temporary-directory", type=Path)
    staging.add_argument("--temporary-file", type=Path)
    parser.add_argument("--check-only", action="store_true")
    parser.add_argument("--require-google", action="store_true")
    parser.add_argument("--require-observations", action="store_true")
    options = parser.parse_args(argv)
    if not options.check_only and options.output is None:
        parser.error("--output is required unless --check-only is used")
    try:
        values = configuration(os.environ if environment is None else environment,
                               require_google=options.require_google,
                               require_observations=options.require_observations)
        if not options.check_only:
            write_configuration(options.output, values, options.temporary_directory,
                                temporary_file=options.temporary_file)
    except ConfigurationError as error:
        print("Service configuration failed: " + str(error))
        return 1
    except OSError:
        print("Service configuration could not be written")
        return 1
    print(json.dumps({"googleConfigured": GOOGLE_FIELD in values,
                      "observationsConfigured": OBSERVATIONS_FIELD in values}, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
