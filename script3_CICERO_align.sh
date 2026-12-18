#!/bin/bash
#SBATCH --account=XXXXX
#SBATCH --partition=default_free
#SBATCH --mem=100G
#SBATCH --time=23:00:00
#SBATCH --cpus-per-task=8
#SBATCH --job-name=rnaseq_align
#SBATCH --output=logs/star_%A_%a.out
#SBATCH --array=1-10%10

# Script to run an array of STAR alignment jobs on a paired list of fastq files,
# producing BAMs ready for RNApeg / CICERO

# Ruth Cranston 2026
[ $# -ne 3 ] && { echo -en \
"\nRuth Cranston 2026\n\n
*** Script to run STAR for a paired list of trimmed fastq files [sample name] [fastq1] [fastq2] (tab delimited sheet).
Runs in current directory. Output directory is created.
<sample sheet> <input dir (relative)> <output dir (relative)>
example run: sbatch ./script3_CICERO_align.sh test_trimmed_sample_sheet.txt test_trimmed_fastq/ test_aligned_array/ *** \n\n" ; exit 1; }

# example run
# sbatch --array=1-5 script3_CICERO_align.sh test_trimmed_sample_sheet.txt test_trimmed_fastq/ test_aligned_array/
# --array=1-5%10 means run array job IDs 1-5 with a maximum of 10 running at once

# Stop if any step fails, so the unsorted BAM is only removed after a successful sort and index
set -eo pipefail

# Set variables
BASE_DIR="$PWD"
SAMPLE_SHEET=$1
INPUT_DIR=${BASE_DIR}/$2
OUTPUT_DIR=${BASE_DIR}/$3

# Pull in the CICERO/RNApeg STAR index path (and PATH/PERL5LIB/CLASSPATH for later steps) from script1_CICERO_index_build.sh's output, rather than hardcoding
CICERO_ENV_FILE="${BASE_DIR}/cicero_rnapeg_env.sh"
if [[ -f "$CICERO_ENV_FILE" ]]; then
    source "$CICERO_ENV_FILE"
else
    echo "ERROR: could not find ${CICERO_ENV_FILE}" >&2
    echo "       Run script1_CICERO_index_build.sh first, or fix the path above if the project moved." >&2
    exit 1
fi
if [[ -z "${STAR_INDEX_DIR:-}" ]] || [[ ! -d "$STAR_INDEX_DIR" ]]; then
    echo "ERROR: STAR_INDEX_DIR ('${STAR_INDEX_DIR:-unset}') from ${CICERO_ENV_FILE} does not exist." >&2
    exit 1
fi

# Load modules
echo -en " * Loading modules...\n"
module --force purge
module load STAR/2.7.11b-GCC-13.2.0
module load SAMtools/1.21-GCC-13.3.0
echo -en " * Environment set up.\n"

# Remove output dir file if exists
mkdir -p ${OUTPUT_DIR}
mkdir -p logs

# Get the correct row for this array task
LINE=$(sed -n "${SLURM_ARRAY_TASK_ID}p" ${SAMPLE_SHEET})
SAMPLE_ID=$(echo $LINE | awk '{print $1}')
FILE1=$(echo $LINE | awk '{print $2}')
FILE2=$(echo $LINE | awk '{print $3}')

echo "Processing sample: ${SAMPLE_ID}"
echo "Task ID: ${SLURM_ARRAY_TASK_ID}"
echo "STAR index: ${STAR_INDEX_DIR}"

# STAR errors if its --outTmpDir already exists - clear any leftovers
rm -rf ${OUTPUT_DIR}TmpDir_${SAMPLE_ID}

# Run STAR - with St Judes Cloud recommended parameters
STAR --runThreadN ${SLURM_CPUS_PER_TASK} \
     --genomeDir ${STAR_INDEX_DIR} \
     --outFileNamePrefix ${OUTPUT_DIR}${SAMPLE_ID}. \
     --outTmpDir ${OUTPUT_DIR}TmpDir_${SAMPLE_ID} \
     --genomeLoad NoSharedMemory \
     --readFilesCommand zcat \
     --outSAMtype BAM Unsorted \
     --outBAMcompression 9 \
     --readFilesIn "${INPUT_DIR}${FILE1}" "${INPUT_DIR}${FILE2}" \
     --outSAMattrRGline ID:${SAMPLE_ID} SM:${SAMPLE_ID} \
     --outSAMunmapped Within \
     --outSAMstrandField intronMotif \
     --outSAMattributes NH HI AS nM NM MD XS \
     --outFilterMultimapScoreRange 1 \
     --outFilterMultimapNmax 20 \
     --outFilterMismatchNmax 10 \
     --alignIntronMax 500000 \
     --alignMatesGapMax 1000000 \
     --sjdbScore 2 \
     --alignSJDBoverhangMin 1 \
     --outFilterMatchNminOverLread 0.66 \
     --outFilterScoreMinOverLread 0.66 \
     --twopassMode Basic

# Sort
mv ${OUTPUT_DIR}${SAMPLE_ID}.Aligned.out.bam ${OUTPUT_DIR}${SAMPLE_ID}.bam
samtools sort -@ ${SLURM_CPUS_PER_TASK} \
         -o ${OUTPUT_DIR}${SAMPLE_ID}.sorted.bam \
         -O 'bam' \
         -l 9 \
         -T ${OUTPUT_DIR}temp_${SAMPLE_ID} \
         ${OUTPUT_DIR}${SAMPLE_ID}.bam
samtools index -b ${OUTPUT_DIR}${SAMPLE_ID}.sorted.bam
rm ${OUTPUT_DIR}${SAMPLE_ID}.bam
