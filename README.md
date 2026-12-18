# CICERO_ncl

Here are five bash scripts which run an end-to-end analysis of RNA-sequencing fusion detection (including `.fastq.gz` trimming) using [CICERO](https://github.com/stjude/CICERO) and its companion tool [RNApeg](https://github.com/stjude/RNApeg) on the Newcastle University server (Comet) with slurm scheduler. CICERO and RNApeg are run with [Apptainer](https://apptainer.org) using the official St. Jude container images, so neither needs to be installed manually. For use with paired-end RNA-sequencing data.

The scripts include:  
* `script1_CICERO_index_build.sh`:
    * RNApeg and CICERO container images are downloaded and saved as local `.sif` files.
    * CICERO reference bundle for GRCh38_no_alt is downloaded from [Zenodo](https://doi.org/10.5281/zenodo.3894739) where necessary.
    * STAR index is generated from the CICERO reference genome.
    * An environment file (`cicero_rnapeg_env.sh`) is created, which passes the container, reference and index locations to the later scripts.
* `script2_trimming.sh`:
    * For trimming of raw `.fastq.gz` files using [TrimGalore](https://github.com/felixkrueger/trimgalore)
    * Includes quality checking using [FastQC](https://github.com/s-andrews/fastqc)
* `script3_CICERO_align.sh`:
    * STAR two-pass alignment is performed using [St. Jude Cloud-recommended parameters](https://stjudecloud.github.io/rfcs/0001-rnaseq-workflow-v2.0.0.html).
    * `.bam` files are sorted and indexed using samtools and saved to disk to allow manual inspection in IGV if required.
* `script4_RNAPeg.sh`:
    * RNApeg is run on the aligned `.bam` files to generate the splice junction files required by CICERO.
* `script5_CICERO.sh`:
    * CICERO fusion analysis is performed using the aligned `.bam` files and RNApeg junction files.
    * Final fusion calls for all samples are copied into a single directory for easy review.

Scripts 2-5 are run as slurm job arrays for parallel processing of multiple samples.

### Setup

* Create a new directory and move into it.
* Git clone this repository.
  ```
  git clone https://github.com/RECranston/CICERO_ncl.git
  ```
* Change into the cloned directory `cd CICERO_ncl`. Make the `.sh` scripts executable
  ```
  chmod +x *.sh
  ```
* Edit the script header of all five scripts to assign the correct account name to the sbatch run.
* Make a directory for the job logs:
  ```
  mkdir -p logs
  ```
* Run the setup script from within the cloned directory.
  ```
  sbatch ./script1_CICERO_index_build.sh
  ```
* The container images and reference bundle will now be downloaded, and the associated STAR index will be generated. The log for this step is saved in the current directory as `slurm_log_[job ID].out`.
* Anything which has already been downloaded or generated is skipped if the script is run again. If the job stops part way through, delete the incomplete file or directory (`containers/*.sif`, `CICERO_reference_GRCh38_no_alt/` or `STAR_index_GRCh38_no_alt/`) before running it again.
* Move all fastq.gz files for analysis (or symlink using `ln -s`) to a sub-directory within the current directory.

### Run the pipeline
* Run all scripts from within the cloned directory, waiting for each step to finish before starting the next.
* Keep all input and output directories within the cloned directory, as this is the only location visible to the RNApeg and CICERO containers. The `.bam` files should not be symlinked from another location, as they will not be found by the containers.
* Parameters required for scripts 2-5 can be checked by running the script in the terminal without any inputs e.g. `./script5_CICERO.sh`.
* Please edit the `--array` script header of scripts 2-5 to assign the correct number of jobs in the array, and jobs to be simultaneously performed. This can usually be defined by the number of rows in the sample sheet e.g. `cat sample_sheet.txt | wc -l`.  
  E.g. this example runs samples 1-10 from the sample sheet, running two samples at a time.
  ```
  #SBATCH --array=1-10%2
  ```

#### Trimming
* Prepare the tab-separated sample sheet for trimming the `fastq.gz` files and save as a `.txt` file. There should be three columns - sample name, R1 file name and R2 file name. Do not include a header row. File names must end in `.fastq.gz`.
  ```
  sample_name  sample1_R1.fastq.gz  sample1_R2.fastq.gz
  ```
  If there are more than one pair of `fastq.gz` files for a sample, combine these into one R1 file and one R2 file before trimming, keeping the files in the same order for R1 and R2. For example:
  ```
  cat sample1_L001_R1.fastq.gz sample1_L002_R1.fastq.gz > sample1_R1_merged.fastq.gz
  cat sample1_L001_R2.fastq.gz sample1_L002_R2.fastq.gz > sample1_R2_merged.fastq.gz
  ```
* Trim the `fastq.gz` files. In the run command, specify the script, `.txt` sample sheet, `input_dir/` and `output_dir/` (note the trailing "/"). For example:
  ```
  sbatch ./script2_trimming.sh my_sample_sheet.txt fastq_dir/ trimmed_fastq/
  ```
* FastQC and trimming reports are saved to `fastqc_output/` within the output directory.
* `script2_trimming.sh` can also be used to trim single-ended data by editing the `FORMAT` parameter within the script to `SINGLE_ENDED`. However, the following alignment step requires paired-end data.

#### Alignment
* Once trimming is completed, prepare a tab-separated `.txt` file of the trimmed `fastq.gz` files in a similar way. Note the change in file suffixes after trimming.
  ```
  sample_name  sample1_R1_val_1.fastq.gz  sample1_R2_val_2.fastq.gz
  ```
* This sample sheet is used for all of the remaining steps. `script4_RNAPeg.sh` and `script5_CICERO.sh` only use the sample names in the first column.
* Run the alignment:
  ```
  sbatch ./script3_CICERO_align.sh [tab delimited sample sheet] [input fastq dir (relative)] [output dir (relative)]
  ```
* `[tab delimited sample sheet]` is the name of the sample sheet (`.txt` file) of trimmed fastq.gz file names and associated sample names created after trimming.
* `[input fastq dir (relative)]` is the location of the directory containing the trimmed fastq.gz files relative to the current directory e.g. `trimmed_fastq/` (note the trailing "/"). This is the output directory from the trimming step.
* Similarly `[output dir (relative)]` is the location of the directory where the aligned data is to be stored, relative to the current directory e.g. `aligned_bams/` (note the trailing "/").
* For example:
  ```
  sbatch ./script3_CICERO_align.sh sample_sheet.txt trimmed_fastq/ aligned_bams/
  ```
* Resulting data is saved to the defined output directory as `[sample_name].sorted.bam` and `[sample_name].sorted.bam.bai`, along with the STAR logs.

#### RNApeg
* Generate the junction files:
  ```
  sbatch ./script4_RNAPeg.sh [tab delimited sample sheet] [input bam dir (relative)] [output dir (relative)]
  ```
* `[input bam dir (relative)]` is the output directory from the alignment step.
* For example:
  ```
  sbatch ./script4_RNAPeg.sh sample_sheet.txt aligned_bams/ rnapeg_junctions/
  ```
* Resulting junction files are saved to the defined output directory. CICERO uses the `[sample_name].sorted.bam.junctions.tab.shifted.tab` file. The `.bed` file can be used to view the junctions in a genome browser.

#### CICERO
* Run the fusion analysis:
  ```
  sbatch ./script5_CICERO.sh [tab delimited sample sheet] [input bam dir (relative)] [input junctions dir (relative)] [output dir (relative)]
  ```
* `[input bam dir (relative)]` is the output directory from the alignment step.
* `[input junctions dir (relative)]` is the output directory from the RNApeg step.
* For example:
  ```
  sbatch ./script5_CICERO.sh sample_sheet.txt aligned_bams/ rnapeg_junctions/ cicero_output/
  ```
* CICERO can take a long time to run, so the script header requests up to 10 days on the `long_free` partition. This can be reduced to 3 days using the `default_free` partition in some cases for quicker results.
* CICERO is run with the following settings, which can be edited within the script. Please see the [CICERO documentation](https://github.com/stjude/CICERO#running) for further details.
    * `-no-optimize` turns off the CICERO default settings so that the values below are used instead.
    * `-t 200000` and `-s 5` mean that samples with more than 200,000 soft-clipped positions require at least 5 supporting reads at each position. This reduces the run time, but fusions with low read support may be missed in these samples.
    * `-c 10` groups soft-clipped positions within this distance as the same site.
    * `-n` is the number of cores, set by `CICERO_CORES`. If this is changed, `--cpus-per-task` in the script header should be changed to match.
* Resulting data is saved to the defined output directory:
    * `final_fusions/[sample_name].final_fusions.txt` contains the final fusion calls for each sample. If no fusions are detected, this file will only contain a header row.
    * `CICERO_output_[sample_name]/` contains the full CICERO output and logs for each sample (in `cicero/`), along with a compressed copy (`cicero_output.tar.gz`), which can be deleted if not required.
* Please see the St. Jude guide to [interpreting results](https://university.stjude.cloud/docs/genomics-platform/workflow-guides/rapid-rnaseq/#interpreting-results) and the [description of the output columns](https://github.com/stjude/CICERO#outputfields). The `final_fusions.txt` files can also be uploaded to [ProteinPaint](https://proteinpaint.stjude.org/FusionEditor/) to view the fusions.
