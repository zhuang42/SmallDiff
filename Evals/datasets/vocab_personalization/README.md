# SayKey Adaptive Vocabulary Personalization Eval Suite

Git-LFS-tracked benchmark datasets derived from four peer-reviewed public ASR contextual-biasing corpora, executed directly against SmallDiff's production Swift [`AdaptiveVocabularyStore`](../../../Sources/SmallDiffCore/Voice/AdaptiveVocabulary.swift) via:

```bash
swift run SmallDiffEval --vocab-eval --dataset-dir Evals/datasets/vocab_personalization
```

## Datasets (Git LFS)

| File | Upstream Public Corpus | Scale | What It Evaluates |
|---|---|---|---|
| `earnings21_conec_stream.jsonl` | **Rev.com Earnings-21** (*Interspeech 2021/2022*, `revdotcom/speech-datasets`) + **ConEC** (*LREC-COLING 2024*, `huangruizhe/ConEC`) | 44 calls, 9 sectors, 3,062 speaker turns, 10,543 entity spans + real investor-relations slide terms | Real financial meetings with company/person/product/acronym entities, both with visible screen/slides and empty-composer cross-session transfer under continuous daily browsing churn (`N = 20,000+`) |
| `aishell_zh_hotwords_stream.jsonl` | **AISHELL-1 Hotword Customization** (`SeACo-Paraformer`, *ICASSP 2024*, `R1ckShi/SeACo-Paraformer`) | 60 speakers, 2,142 Mandarin utterances, 2,463 Chinese hotword mentions | Real Chinese proper nouns, person names, and organization entities across multi-utterance topic sessions (`N = 20,000+`) |
| `librispeech_rare_stream.jsonl` | **LibriSpeech `is21_deep_bias`** (*Interspeech 2021*, `facebookresearch/fbai-speech`) | 73 speakers, 177 chapters, 5,559 utterances (`test-clean` + `test-other`), 10,940 rare-word mentions | Long-tail English rare words across interleaved speakers and document chapters (`N = 20,000+`) |
| `rare_distractors_30k.json` | LibriSpeech `all_rare_words.txt` (209k rare-word catalog) + Earnings-21 Fortune 500 `distractor_list.txt` | 30,000 real rare words | Realistic 20,000-entry personal vocabulary scaling, ubiquitous cross-app noise, and continuous daily browsing churn |

## Metrics & CI Quality Gate

Every track evaluates strictly causally (`t = 0ms`, before the target utterance is spoken, zero future leakage) for both SayKey ASR engines:

- **Apple `SpeechAnalyzer` (`DictationTranscriber`)**: `Recall@100`, `NDCG@100`
- **Google `gemini-transcribe-live-1`**: `Recall@1000`, `MRR`
- **Native Swift Latency**: mean wall-clock ms/query at `N = 20,000+`

CI enforces concrete quality gains of the production Swift `AdaptiveVocabularyStore` (`ACT-R + PMI`) over `LRU`, `Live + LRU`, and `LFU` baselines, plus non-starvation under 220 stale user corrections (`Stress 4A`) and cross-app ubiquitous noise resistance (`Stress 4B/4C`).
