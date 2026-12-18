#!/bin/bash -eu
#SBATCH --account=XXXXX
#SBATCH --partition=default_free
#SBATCH --mem=16G
#SBATCH  --cpus-per-task=2
#SBATCH --time=12:00:00
#SBATCH --job-name=RNApeg
#SBATCH --output=logs/rnapeg_%A_%a.out
#SBATCH --array=1-10%10

# script4_RNAPeg.sh

# Runs RNApeg via apptainer (official St Jude container image) as a SLURM array job - one
# sample per task - to generate junctions files for CICERO.
# The container image and reference paths (FASTA/refFlat) come from script1_CICERO_index_build.sh
# via cicero_rnapeg_env.sh.

# Ruth Cranston 2026 (adapted from the 2022 Singularity-based version)

[ $# -ne 3 ] && { echo -en \
"\nRuth Cranston 2026\n\n
*** Runs RNApeg as an array job for a sample sheet of aligned BAMs.
Sample sheet only needs SAMPLE_ID in column 1 (matches script3_CICERO_align.sh's sample sheet, extra columns are ignored).
BAMs are expected at <input bam path>/<SAMPLE_ID>.sorted.bam (+ .bai index), i.e. exactly what script3_CICERO_align.sh produces.
Paths given are relative to the current directory.
<tab delimited sample sheet> <input bam path> <final data location>
example run: sbatch ./script4_RNAPeg.sh sample_sheet.txt aligned_bams/ rnapeg_junctions/ *** \n\n" ; exit 1; }

set -o pipefail

hostname
date

# Set variables

BASE_DIR="$PWD"

SAMPLE_SHEET=$1
FULL_BAM_PATH=${BASE_DIR}/${2%/}
FINAL_OUTPUT_DIR=${BASE_DIR}/${3%/}

# Whole project tree bound into the container at the same path, so none of the absolute
# paths below (BAM, reference files, output dirs) need rewriting for the container's view
BIND_ROOT="${BASE_DIR}/"


# Load modules
echo -en "Loading modules...\n"

module --force purge
module load apptainer/1.4.1
module load SAMtools/1.21-GCC-13.3.0

echo -en "Environment set up.\n\n"

# Pull in the RNApeg container image path and reference file paths from script1's output
CICERO_ENV_FILE="${BASE_DIR}/cicero_rnapeg_env.sh"
if [[ -f "$CICERO_ENV_FILE" ]]; then
    source "$CICERO_ENV_FILE"
else
    echo "ERROR: could not find ${CICERO_ENV_FILE}" >&2
    echo "       Run script1_CICERO_index_build.sh first, or fix the path above if the project moved." >&2
    exit 1
fi

if [[ ! -f "${RNAPEG_SIF:-}" ]]; then
    echo "ERROR: RNApeg container image not found at '${RNAPEG_SIF:-<unset>}'." >&2
    echo "       Rerun script1_CICERO_index_build.sh." >&2
    exit 1
fi

# Sanity-check the reference files this run depends on
for f in "${CICERO_FASTA:-}" "${CICERO_FASTA:-}.fai" "${CICERO_REFFLAT:-}"; do
    if [[ ! -f "$f" ]]; then
        echo "ERROR: expected reference file '$f' not found - check ${CICERO_ENV_FILE}" >&2
        exit 1
    fi
done
echo ""

mkdir -p logs
mkdir -p ${FINAL_OUTPUT_DIR}


# Get the correct row for this array task
LINE=$(sed -n "${SLURM_ARRAY_TASK_ID}p" ${SAMPLE_SHEET})
SAMPLE_ID=$(echo $LINE | awk '{print $1}')

echo "Processing sample: ${SAMPLE_ID}"
echo "Task ID: ${SLURM_ARRAY_TASK_ID}"

# BAM naming matches script3_CICERO_align.sh's output: <SAMPLE_ID>.sorted.bam
BAMFILE=${FULL_BAM_PATH}/${SAMPLE_ID}.sorted.bam

if [[ ! -f "$BAMFILE" ]]; then
    echo "ERROR: ${SAMPLE_ID} - expected BAM not found: ${BAMFILE}" >&2
    exit 1
fi
if [[ ! -f "${BAMFILE}.bai" ]]; then
    echo "ERROR: ${SAMPLE_ID} - expected BAM index not found: ${BAMFILE}.bai" >&2
    exit 1
fi
samtools quickcheck "$BAMFILE" || { echo "ERROR: ${SAMPLE_ID} - samtools quickcheck failed on ${BAMFILE}" >&2; exit 1; }

# Own scratch subdir per task (keyed on SAMPLE_ID, not shared) - array tasks run concurrently,
# so a shared working directory risks one task's cleanup deleting another task's in-flight files
JUNC_OUTPUT_PATH=${FINAL_OUTPUT_DIR}/junctions_${SAMPLE_ID}
mkdir -p ${JUNC_OUTPUT_PATH}


### Run RNApeg

echo -ne " - RNApeg for ${SAMPLE_ID} happening now..\n"

# RNApeg.sh [-h] -b bamfile -r refflat -f fasta [-rg refgene] [-O output_dir]
# -rg defaults to -r if omitted; kept explicit to match the previous Singularity-based invocation
# -O writes output straight to a given directory
apptainer exec --containall --bind "${BIND_ROOT}:${BIND_ROOT}" "$RNAPEG_SIF" \
    RNApeg.sh \
        -b "${BAMFILE}" \
        -r "${CICERO_REFFLAT}" \
        -f "${CICERO_FASTA}" \
        -rg "${CICERO_REFFLAT}" \
        -O "${JUNC_OUTPUT_PATH}"

# Output filenames are derived from the BAM's basename (<SAMPLE_ID>.sorted.bam)
mv ${JUNC_OUTPUT_PATH}/${SAMPLE_ID}.sorted.bam.junctions.tab ${FINAL_OUTPUT_DIR}/
mv ${JUNC_OUTPUT_PATH}/${SAMPLE_ID}.sorted.bam.junctions.tab.shifted.bed ${FINAL_OUTPUT_DIR}/
mv ${JUNC_OUTPUT_PATH}/${SAMPLE_ID}.sorted.bam.junctions.tab.shifted.tab ${FINAL_OUTPUT_DIR}/
mv ${JUNC_OUTPUT_PATH}/${SAMPLE_ID}.sorted.bam.junctions.tab.shifted.tab.annotated.tab ${FINAL_OUTPUT_DIR}/

rm -rf ${JUNC_OUTPUT_PATH}

echo -ne " - RNApeg for ${SAMPLE_ID} complete.\n"
