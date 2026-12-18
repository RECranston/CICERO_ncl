#!/bin/bash -eu
#SBATCH --account=XXXXX
#SBATCH --partition=long_free
#SBATCH --mem=128G
#SBATCH --cpus-per-task=5
#SBATCH --time=10-00:00:00
#SBATCH --job-name=CICERO
#SBATCH --output=logs/cicero_%A_%a.out
#SBATCH --array=1-10%10

# script5_CICERO.sh

# Runs CICERO via apptainer (official St Jude container image) as a SLURM array job - one
# sample per task. The container image and reference paths come from script1_CICERO_index_build.sh
# via cicero_rnapeg_env.sh. Junctions files are expected to already exist from script4_RNAPeg.sh.

# Ruth Cranston 2026 (adapted from the 2022 Singularity-based version)

[ $# -ne 4 ] && { echo -en \
"\nRuth Cranston 2026\n\n
*** Runs CICERO as an array job for a sample sheet of aligned BAMs + RNApeg junctions.
Sample sheet only needs SAMPLE_ID in column 1 (matches script3_CICERO_align.sh's sample sheet, extra columns are ignored).
BAMs are expected at <input bam path>/<SAMPLE_ID>.sorted.bam (+ .bai index), matching script3_CICERO_align.sh.
Junctions files are expected at <input junctions path>/<SAMPLE_ID>.sorted.bam.junctions.tab.shifted.tab, matching script4_RNAPeg.sh.
Paths given are relative to the current directory.
<tab delimited sample sheet> <input bam path> <input junctions path> <output dir>
example run: sbatch ./script5_CICERO.sh sample_sheet.txt aligned_bams/ rnapeg_junctions/ cicero_output/ *** \n\n" ; exit 1; }

set -o pipefail

hostname
date

# Set variables

BASE_DIR="$PWD"

SAMPLE_SHEET=$1
FULL_BAM_PATH=${BASE_DIR}/${2%/}
JUNC_PATH=${BASE_DIR}/${3%/}
FULL_OUTPUT_DIR=${BASE_DIR}/${4%/}

CICERO_CORES=5   # matches --cpus-per-task above

# Whole project tree bound into the container at the same path, so none of the absolute
# paths below (BAM, reference files, output dirs) need rewriting for the container's view
BIND_ROOT="${BASE_DIR}/"


# Load modules
echo -en "Loading modules...\n"


module --force purge
module load apptainer/1.4.1
module load SAMtools/1.21-GCC-13.3.0

echo -en "Environment set up.\n\n"

# Pull in the CICERO container image path and reference file paths from script1's output
CICERO_ENV_FILE="${BASE_DIR}/cicero_rnapeg_env.sh"
if [[ -f "$CICERO_ENV_FILE" ]]; then
    source "$CICERO_ENV_FILE"
else
    echo "ERROR: could not find ${CICERO_ENV_FILE}" >&2
    echo "       Run script1_CICERO_index_build.sh first, or fix the path above if the project moved." >&2
    exit 1
fi

if [[ ! -f "${CICERO_SIF:-}" ]]; then
    echo "ERROR: CICERO container image not found at '${CICERO_SIF:-<unset>}'." >&2
    echo "       Rerun script1_CICERO_index_build.sh." >&2
    exit 1
fi

# CICERO's reference bundle root needs to directly contain Homo_sapiens/ - the extracted
# tarball has an extra 'reference' directory level above that, so add it here
CICERO_REF_ROOT="${CICERO_REFDIR}/reference"
if [[ ! -d "${CICERO_REF_ROOT}/Homo_sapiens" ]]; then
    echo "ERROR: expected ${CICERO_REF_ROOT}/Homo_sapiens not found - check CICERO_REFDIR in ${CICERO_ENV_FILE}" >&2
    exit 1
fi
echo ""

mkdir -p logs
mkdir -p "$FULL_OUTPUT_DIR"


# Get the correct row for this array task
LINE=$(sed -n "${SLURM_ARRAY_TASK_ID}p" ${SAMPLE_SHEET})
SAMPLE_ID=$(echo $LINE | awk '{print $1}')

echo "Processing sample: ${SAMPLE_ID}"
echo "Task ID: ${SLURM_ARRAY_TASK_ID}"

# BAM naming matches script3_CICERO_align.sh's output: <SAMPLE_ID>.sorted.bam
BAMFILE=${FULL_BAM_PATH}/${SAMPLE_ID}.sorted.bam
# Junctions filename matches script4_RNAPeg.sh's output naming
JUNCFILE=${JUNC_PATH}/${SAMPLE_ID}.sorted.bam.junctions.tab.shifted.tab

if [[ ! -f "$BAMFILE" ]]; then
    echo "ERROR: ${SAMPLE_ID} - expected BAM not found: ${BAMFILE}" >&2
    exit 1
fi
if [[ ! -f "${BAMFILE}.bai" ]]; then
    echo "ERROR: ${SAMPLE_ID} - expected BAM index not found: ${BAMFILE}.bai" >&2
    exit 1
fi
if [[ ! -f "$JUNCFILE" ]]; then
    echo "ERROR: ${SAMPLE_ID} - expected junctions file not found: ${JUNCFILE}" >&2
    exit 1
fi
samtools quickcheck "$BAMFILE" || { echo "ERROR: ${SAMPLE_ID} - samtools quickcheck failed on ${BAMFILE}" >&2; exit 1; }

# Cicero.sh writes cicero_output.tar.gz one level above its output directory, so each sample
# gets its own parent directory - otherwise all array tasks write to the same archive
SAMPLE_OUTPUT_DIR=${FULL_OUTPUT_DIR}/CICERO_output_${SAMPLE_ID}
CICERO_OUTPUT=${SAMPLE_OUTPUT_DIR}/cicero
mkdir -p "$CICERO_OUTPUT"

# CICERO's sub-tools (blat/cap3/samtools, all bundled in the container) can fall back to
# system /tmp for scratch space, which caused a "No space left on device" failure previously
# (WorkingFile.pm). With --containall the container's own /tmp is only 64MB by default and TMPDIR
# is not passed in, so this directory is bound over the container's /tmp instead.
# Unique per sample since array tasks run concurrently.
export TMPDIR=${FULL_OUTPUT_DIR}/tmp_${SAMPLE_ID}
mkdir -p "$TMPDIR"


### Blat port - unique per task to avoid gfServer port clashes between concurrent tasks

BLAT_PORT=$(( 20000 + SLURM_JOB_ID % 40000 ))
if command -v ss > /dev/null 2>&1; then
    while [[ -n "$(ss -ltnH "sport = :${BLAT_PORT}" 2>/dev/null)" ]]; do
        BLAT_PORT=$(( BLAT_PORT + 1 ))
    done
fi

# CICERO uses a non-zero BLAT_PORT from its config template as-is
CFG_DIR=${CICERO_OUTPUT}/cicero_configs
rm -rf "$CFG_DIR"
apptainer exec --containall --bind "${BIND_ROOT}:${BIND_ROOT}" "$CICERO_SIF" \
    cp -r /opt/cicero/configs "$CFG_DIR"
chmod -R u+w "$CFG_DIR"
sed -i -E "s/^(BLAT_PORT\s+)0\s*$/\1${BLAT_PORT}/" "$CFG_DIR"/genome/*.template.txt
grep -Eq "^BLAT_PORT\s+${BLAT_PORT}\s*$" "$CFG_DIR/genome/${CICERO_GENOME_BUILD}.template.txt" \
    || { echo "ERROR: ${SAMPLE_ID} - failed to set BLAT_PORT" >&2; exit 1; }
echo "Using blat port: ${BLAT_PORT}"


### Run CICERO

echo -ne " - CICERO for ${SAMPLE_ID} happening now..\n"

# Purely observational - runs alongside CICERO without touching its own logic at all.
# gfServer was seen to disappear partway through a long run on the native build; kept here
# for one more run to confirm the container-packaged gfServer doesn't hit the same issue.
(
    while true; do
        echo "$(date '+%Y-%m-%d %H:%M:%S') - $(pgrep -fa gfServer || echo 'NO gfServer PROCESS FOUND')"
        sleep 300
    done
) > "${SAMPLE_OUTPUT_DIR}/gfserver_monitor.log" 2>&1 &
MONITOR_PID=$!

# Remove any result from a previous run, so it can't be mistaken for this one
CICERO_FUSIONS_FILE=${CICERO_OUTPUT}/CICERO_DATADIR/${SAMPLE_ID}.sorted/final_fusions.txt
rm -f "$CICERO_FUSIONS_FILE"

# Exit code is kept rather than stopping here, as Cicero.sh's last step is only making the
# archive - if just that fails, the final fusions are still copied below
CICERO_EXIT=0
apptainer exec --containall --bind "${BIND_ROOT}:${BIND_ROOT}" --bind "${TMPDIR}:/tmp" --bind "${CFG_DIR}:/opt/cicero/configs" "$CICERO_SIF" \
	  Cicero.sh \
              -b "${BAMFILE}" \
              -r "${CICERO_REF_ROOT}" \
              -j "${JUNCFILE}" \
              -n "${CICERO_CORES}" \
              -no-optimize \
              -s 5 \
              -c 10 \
              -t 200000 \
              -g "${CICERO_GENOME_BUILD}" \
              -o "${CICERO_OUTPUT}" || CICERO_EXIT=$?

kill "$MONITOR_PID" 2>/dev/null || true

# Copy the final fusion calls to a shared, easily-found location, prefixed with the sample ID
FINAL_FUSIONS_DIR=${FULL_OUTPUT_DIR}/final_fusions
mkdir -p "$FINAL_FUSIONS_DIR"

if [[ -f "$CICERO_FUSIONS_FILE" ]]; then
    cp "$CICERO_FUSIONS_FILE" "${FINAL_FUSIONS_DIR}/${SAMPLE_ID}.final_fusions.txt"
    echo " * Copied final fusions to ${FINAL_FUSIONS_DIR}/${SAMPLE_ID}.final_fusions.txt"
else
    # CICERO writes a header-only file when no fusions pass filtering, so a missing file is a failure
    echo "ERROR: ${SAMPLE_ID} - no final_fusions.txt found (Cicero.sh exit code ${CICERO_EXIT}), CICERO did not finish." >&2
    echo "       Check the .err files in ${CICERO_OUTPUT}" >&2
    exit 1
fi

if [[ "$CICERO_EXIT" -ne 0 ]]; then
    echo "WARNING: ${SAMPLE_ID} - Cicero.sh exited with code ${CICERO_EXIT} after writing final_fusions.txt, check the log above" >&2
fi

rm -rf "$TMPDIR"

echo -ne " - CICERO for ${SAMPLE_ID} complete.\n"
