#!/bin/bash
#SBATCH --account=XXXXX
#SBATCH --partition=default_free
#SBATCH --mem=50G
#SBATCH --cpus-per-task=10
#SBATCH --time=24:00:00
#SBATCH --job-name=cicero_prep
#SBATCH --output=slurm_log_%j.out

# script1_CICERO_index_build.sh

# Sets up RNApeg + CICERO via apptainer (official St Jude container images from ghcr.io) rather
# than native builds, downloads the CICERO GRCh38_no_alt reference bundle, and builds the shared
# STAR index. Runs in current directory.

# CICERO only supports two specific genome builds: GRCh37-lite or GRCh38_no_alt, distributed as
# CICERO-specific reference bundles on Zenodo (FASTA + refFlat + annotation). CICERO is no longer
# updated, so the reference URL below is hardcoded rather than resolved.

# Ruth Cranston 2026

[ $# -ne 0 ] && { echo -en \
"\nRuth Cranston 2026\n\n
*** Script to set up RNApeg + CICERO via apptainer (official St Jude container images)
and build the shared STAR index for GRCh38_no_alt. Runs in current directory. *** \n\n" ; exit 1; }

set -uo pipefail

# Set variables

BASE_DIR="$PWD"
CONTAINER_DIR=${BASE_DIR}/containers
RNAPEG_SIF=${CONTAINER_DIR}/rnapeg.sif
CICERO_SIF=${CONTAINER_DIR}/cicero.sif

REF_DIR=${BASE_DIR}/CICERO_reference_GRCh38_no_alt
REF_TARBALL_URL="https://zenodo.org/records/5088371/files/reference.tar.gz?download=1"  # DOI 10.5281/zenodo.3894739, md5:c2a35c360539c18c0f42cb26c686cb0e
STAR_INDEX_DIR=${BASE_DIR}/STAR_index_GRCh38_no_alt

GENOME_BUILD="GRCh38_no_alt"
NCPU="${SLURM_CPUS_PER_TASK:-8}"

mkdir -p "$CONTAINER_DIR"


# Load modules
echo -en "Loading modules...\n"

module --force purge
module load STAR/2.7.11b-GCC-13.2.0
module load apptainer/1.4.1
module load SAMtools/1.21-GCC-13.3.0

echo -en "Environment set up.\n\n"

echo "STAR version detected: $(STAR --version)"
echo ""


### RNApeg + CICERO container images (official St Jude, via apptainer)
# Pulled once here (converted to local .sif files) rather than per-task in script4/script5,
# avoiding repeated OCI->SIF conversion overhead on every array task.
# :latest used here since that's what's been confirmed working - worth pinning an exact
# version tag instead (e.g. ghcr.io/stjude/cicero:v1.9.6) for long-term reproducibility.

echo "Detecting if RNApeg container image is present"
if [[ -f "$RNAPEG_SIF" ]]; then
    echo " * ${RNAPEG_SIF} exists, no need to re-pull"
else
    echo " * ${RNAPEG_SIF} not found, pulling now..."
    apptainer pull "$RNAPEG_SIF" docker://ghcr.io/stjude/rnapeg:latest
fi

echo "Detecting if CICERO container image is present"
if [[ -f "$CICERO_SIF" ]]; then
    echo " * ${CICERO_SIF} exists, no need to re-pull"
else
    echo " * ${CICERO_SIF} not found, pulling now..."
    apptainer pull "$CICERO_SIF" docker://ghcr.io/stjude/cicero:latest
fi
echo ""


### CICERO reference bundle (GRCh38_no_alt) - FASTA, refFlat, annotation
echo "Detecting if CICERO reference bundle (${GENOME_BUILD}) is present"
if [[ -d "$REF_DIR" ]] && [[ -n "$(ls -A "$REF_DIR" 2>/dev/null)" ]]; then
    echo " * ${REF_DIR} exists, no need to re-download"
else
    echo " * ${REF_DIR} not found, downloading..."
    mkdir -p "$REF_DIR"
    if ! wget -O "${REF_DIR}/cicero_reference.tar.gz" "$REF_TARBALL_URL"; then
        echo "ERROR: download failed (Zenodo returned an error - check the wget output above)." >&2
        echo "       This is usually transient on Zenodo's end - wait a few minutes and rerun." >&2
        rm -f "${REF_DIR}/cicero_reference.tar.gz"
        rmdir --ignore-fail-on-non-empty "$REF_DIR" 2>/dev/null || true
        exit 1
    fi
    echo "   Extracting (this bundle is ~1.6GB compressed - check disk quota if this fails)..."
    tar -xzf "${REF_DIR}/cicero_reference.tar.gz" -C "$REF_DIR"
fi
echo ""

# Locate the FASTA / refFlat / GTF inside the extracted bundle.
CICERO_FASTA=$(find "$REF_DIR" -iname "${GENOME_BUILD}.fa" 2>/dev/null | head -n1)
CICERO_REFFLAT=$(find "$REF_DIR" -ipath "*RefSeq/refFlat.txt" 2>/dev/null | head -n1)
CICERO_GTF=$(find "$REF_DIR" -iname "*.gtf" 2>/dev/null | head -n1)

echo "Reference files located:"
echo "  FASTA:   ${CICERO_FASTA:-NOT FOUND}"
echo "  refFlat: ${CICERO_REFFLAT:-NOT FOUND - locate manually, RNApeg needs this via -r}"
echo "  GTF:     ${CICERO_GTF:-NOT FOUND - STAR index will be built without --sjdbGTFfile}"

if [[ -z "$CICERO_FASTA" ]]; then
    echo "ERROR: could not locate ${GENOME_BUILD}.fa inside ${REF_DIR}."
    echo "       Check the extracted layout manually - CICERO's genome build (-g flag)"
    echo "       and this FASTA must match exactly."
    exit 1
fi

if [[ ! -f "${CICERO_FASTA}.fai" ]]; then
    echo "Indexing FASTA with samtools faidx (required by RNApeg)..."
    samtools faidx "$CICERO_FASTA"
fi
echo ""

### Shared STAR index, built from the CICERO reference FASTA
#    (NOT a separately-downloaded UCSC hg38 - CICERO/RNApeg require their own GRCh38_no_alt FASTA specifically)
echo "Detecting if STAR index is present"
if [[ -d "$STAR_INDEX_DIR" ]] && [[ -n "$(ls -A "$STAR_INDEX_DIR" 2>/dev/null)" ]]; then
    echo " * ${STAR_INDEX_DIR} exists, no need to re-create"
else
    echo " * ${STAR_INDEX_DIR} not found, building STAR index..."
    mkdir -p "$STAR_INDEX_DIR"

    STAR_ARGS=(--runThreadN "$NCPU" --runMode genomeGenerate \
               --genomeDir "$STAR_INDEX_DIR" --genomeFastaFiles "$CICERO_FASTA")

    if [[ -n "$CICERO_GTF" ]]; then
        STAR_ARGS+=(--sjdbGTFfile "$CICERO_GTF" --sjdbOverhang 100)
    else
        echo "   ! No GTF found in the reference bundle - building index from FASTA only."
        echo "     Supply --sjdbGTFfile at alignment time instead (or two-pass per sample)."
    fi

    STAR "${STAR_ARGS[@]}"
fi
echo ""

### Write an env file for script4 (RNApeg) / script5 (CICERO) to source
ENV_FILE=${BASE_DIR}/cicero_rnapeg_env.sh
cat > "$ENV_FILE" <<EOF
# Source this before running RNApeg / CICERO / the alignment script.
# Generated by script1_CICERO_index_build.sh - Ruth Cranston 2026
export RNAPEG_SIF="${RNAPEG_SIF}"
export CICERO_SIF="${CICERO_SIF}"
export CICERO_GENOME_BUILD="${GENOME_BUILD}"
export CICERO_REFDIR="${REF_DIR}"
export CICERO_FASTA="${CICERO_FASTA}"
export CICERO_REFFLAT="${CICERO_REFFLAT}"
export STAR_INDEX_DIR="${STAR_INDEX_DIR}"
EOF
echo "Environment file written: ${ENV_FILE}"
echo "  -> 'source ${ENV_FILE}' before running RNApeg, CICERO, or the STAR alignment script"
echo ""

echo -en "*** All done ***\n\n"
