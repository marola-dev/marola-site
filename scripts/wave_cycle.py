"""Pick the newest complete GFS wind cycle when piabrota3 accepts a scheduled job."""

import json
from datetime import UTC, datetime, timedelta
from urllib.error import HTTPError
from urllib.request import urlopen

FORMAT = "%Y-%m-%dT%HZ"


def ready(cycle):
    url = (
        f"https://noaa-gfs-bdp-pds.s3.amazonaws.com/gfs.{cycle:%Y%m%d}/{cycle:%H}/"
        f"atmos/gfs.t{cycle:%H}z.pgrb2.0p25.f168.idx"
    )
    try:
        with urlopen(url, timeout=20) as response:
            index = response.read().decode()
    except HTTPError as error:
        if error.code in (403, 404):
            return False
        raise
    return all(
        f":{component}:10 m above ground:168 hour fcst:" in index for component in ("UGRD", "VGRD")
    )


def newest(now, published):
    candidate = now.replace(hour=now.hour // 6 * 6, minute=0, second=0, microsecond=0)
    for _ in range(5):
        if candidate <= published:
            break
        if ready(candidate):
            return candidate.strftime(FORMAT)
        candidate -= timedelta(hours=6)
    return ""


if __name__ == "__main__":
    with urlopen("https://marola.dev/waves/global/latest.json", timeout=20) as response:
        live = datetime.strptime(json.load(response)["run_init"], FORMAT).replace(tzinfo=UTC)
    print(newest(datetime.now(UTC), live))
