# Full Closed-Loop Real-Audio ASR Evaluation Dataset (Git LFS)

30 paired real-human-speech journeys (**60 real 16 kHz mono 16-bit PCM WAV clips**, tracked via Git LFS) validating SmallDiff's entire end-to-end personalization loop on **actual production Swift code**:

```
Stage 1 (Cold Start, Clip #1)
  -> Stage 2 (User Edit -> Production PostDictationEditLearner + Apple NLTokenizer -> AdaptiveVocabularyStore)
  -> Stage 3 (2-Hour Cross-App Chrome/Safari Browsing Churn, N=20,000+ store)
  -> Stage 4 (Re-Verification on Brand-New Real Audio Clip #2 containing the same entity in a different sentence)
```

## Datasets (Curated Strictly by Objective Corpus Rarity — Zero Cherry-Picking)
1. **Chinese (`zh-CN`, 15 pairs / 30 clips)**: **AISHELL-1 `test`** (`TwinkStart/AISHELL-1`, OpenSLR SLR33) × **SeACo-Paraformer** (*ICASSP 2024*, `R1ckShi/SeACo-Paraformer`) `r1-hotword` named entities appearing across two distinct sentences by the same speaker.
2. **English (`en-US`, 15 pairs / 30 clips)**: **LibriSpeech `test-other`** (`openslr/librispeech_asr`, OpenSLR SLR12) × **Meta AI `is21_deep_bias`** (*Interspeech 2021*, `facebookresearch/fbai-speech`) recurring out-of-vocabulary proper nouns & low-frequency domain terms across two distinct sentences in the same chapter.

## Running Full Closed-Loop Eval (macOS 26+)

```bash
swift run -c release SmallDiffEval --apple-asr-eval \
  --asr-dataset-dir Evals/datasets/asr_audio_eval \
  --dataset-dir Evals/datasets/vocab_personalization
```
