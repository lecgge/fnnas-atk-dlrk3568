#!/bin/bash
# Restore the registration of one explicitly identified fnOS Basic Btrfs volume.
set -euo pipefail

manifest=/etc/fnnas-atk/recovery-volume.conf
if [[ ${1:-} == --validate ]]; then
    manifest=$2
fi

mapfile -t lines < "$manifest"
if (( ${#lines[@]} != 1 )); then
    echo "Expected one line: volume ID, mapper name, Btrfs UUID" >&2
    exit 1
fi
line=${lines[0]%$'\r'}
read -r id mapper fs_uuid extra <<< "$line"
if [[ ! $id =~ ^[1-9][0-9]{0,8}$ ||
      ! $mapper =~ ^trim_[0-9a-f]{8}(_[0-9a-f]{4}){3}_[0-9a-f]{12}-0$ ||
      ! $fs_uuid =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ||
      -n $extra ]]; then
    echo "Invalid fnOS Basic volume recovery manifest" >&2
    exit 1
fi
if [[ ${1:-} == --validate ]]; then
    exit 0
fi

state_dir=/var/lib/fnnas-atk
done_file="$state_dir/storage-recovered"
[[ ! -e $done_file ]] || exit 0

activate_volume_stack() {
    local mdadm_bin md state vg_name
    vg_name="${mapper%-0}"
    mdadm_bin=$(command -v mdadm || true)
    if [[ -x /usr/trim/bin/mdadm ]]; then
        mdadm_bin=/usr/trim/bin/mdadm
    fi
    if [[ -n $mdadm_bin ]]; then
        "$mdadm_bin" --assemble --scan >/dev/null 2>&1 || true
        for md in /sys/block/md*; do
            [[ -r $md/md/array_state ]] || continue
            state=$(<"$md/md/array_state")
            if [[ $state == inactive || $state == clear ]]; then
                "$mdadm_bin" --run "/dev/${md##*/}" >/dev/null 2>&1 || true
            fi
        done
    fi
    if command -v lvm >/dev/null 2>&1; then
        lvm pvscan --cache >/dev/null 2>&1 || true
        lvm vgchange -ay "$vg_name" >/dev/null 2>&1 || true
    fi
}

dev="/dev/mapper/$mapper"
activated=0
for (( attempt = 0; attempt < 20; attempt++ )); do
    [[ ! -b $dev ]] || break
    if (( attempt == 3 && activated == 0 )); then
        activate_volume_stack
        activated=1
        [[ ! -b $dev ]] || break
    fi
    sleep 1
done
if [[ ! -b $dev ]]; then
    echo "Volume $mapper is unavailable. Recovery can retry on a later boot."
    exit 0
fi
if [[ $(blkid -p -s TYPE -o value "$dev") != btrfs ||
      $(blkid -p -s UUID -o value "$dev") != "$fs_uuid" ]]; then
    echo "Volume $mapper did not match the expected Btrfs UUID" >&2
    exit 1
fi

target="/vol$id"
mounted_source=$(findmnt -rnv -o SOURCE --mountpoint "$target" || true)
if [[ -L $target || ( -n $mounted_source && ! $mounted_source -ef $dev ) ]]; then
    echo "Volume mount point $target is occupied" >&2
    exit 1
fi
if [[ -z $mounted_source ]]; then
    while IFS= read -r source; do
        if [[ $source -ef $dev ]]; then
            echo "Volume $mapper is already mounted elsewhere" >&2
            exit 1
        fi
    done < <(findmnt -rnv -t btrfs -o SOURCE)
    mkdir -p -- "$target"
    if [[ -n $(find "$target" -mindepth 1 -maxdepth 1 -print -quit) ]]; then
        echo "Volume mount point $target is not empty" >&2
        exit 1
    fi
fi

pg_ready=0
for (( attempt = 0; attempt < 15; attempt++ )); do
    if runuser -u postgres -- env PGCONNECT_TIMEOUT=3 \
        psql -X -qAt -d postgres -c 'SELECT 1' >/dev/null 2>&1; then
        pg_ready=1
        break
    fi
    sleep 1
done
if (( pg_ready == 0 )); then
    echo "PostgreSQL is not ready yet. Recovery can retry on a later boot." >&2
    exit 1
fi

# On a fresh fnOS image, triminit creates database "trim" and storage.hdl creates public.mount.
# Ensure both exist with the exact fnOS schema before trim_init.service runs.
has_trim_db=$(runuser -u postgres -- env PGCONNECT_TIMEOUT=5 \
    PGOPTIONS='-c client_min_messages=warning -c statement_timeout=8000 -c lock_timeout=3000' \
    psql -X -qAt -v ON_ERROR_STOP=1 -d postgres \
    -c "SELECT 1 FROM pg_database WHERE datname = 'trim'")
if [[ $has_trim_db != 1 ]]; then
    runuser -u postgres -- env PGCONNECT_TIMEOUT=5 \
        PGOPTIONS='-c client_min_messages=warning -c statement_timeout=8000 -c lock_timeout=3000' \
        psql -X -qAt -v ON_ERROR_STOP=1 -d postgres \
        -c 'CREATE DATABASE trim;'
fi

# Only add a missing row to a fresh database. Never replace an existing volume.
registered=$(runuser -u postgres -- env PGCONNECT_TIMEOUT=5 \
    PGOPTIONS='-c client_min_messages=warning -c statement_timeout=8000 -c lock_timeout=3000' \
    psql -X -qAt -v ON_ERROR_STOP=1 -v id="$id" -v mapper="$mapper" -d trim <<'SQL'
BEGIN;
CREATE TABLE IF NOT EXISTS public.mount (
    id integer NOT NULL UNIQUE,
    uuid character varying(128) NOT NULL UNIQUE,
    comment character varying(128),
    sync_speed_min integer DEFAULT -1,
    sync_speed_max integer DEFAULT -1,
    stripe_cache_size integer DEFAULT -1,
    warn_frsize integer DEFAULT 10,
    grow character varying(128),
    state integer DEFAULT 0,
    pool_type integer DEFAULT 0,
    PRIMARY KEY (uuid)
);
LOCK TABLE public.mount IN SHARE ROW EXCLUSIVE MODE;
INSERT INTO public.mount
    (id, uuid, comment, sync_speed_min, sync_speed_max, stripe_cache_size,
     warn_frsize, grow, state, pool_type)
SELECT :'id'::integer, :'mapper', '', -1, -1, 4096, 10, NULL, 0, 0
WHERE NOT EXISTS (SELECT 1 FROM public.mount);
SELECT 1 FROM public.mount
WHERE id = :'id'::integer AND uuid = :'mapper' AND state = 0 AND pool_type = 0;
COMMIT;
SQL
)
if [[ $registered != 1 ]]; then
    echo "Existing fnOS registrations do not match $mapper at $target" >&2
    exit 1
fi

if [[ -z $mounted_source ]]; then
    mount -t btrfs -o relatime,trimacl,space_cache=v2 -- "$dev" "$target"
fi
mkdir -p -- "$state_dir"
touch -- "$done_file"
echo "Recovered fnOS storage volume $id at $target"
