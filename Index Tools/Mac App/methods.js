window.methods = [
  {
    "id": "core",
    "label": "all papers",
    "sources": [
      {
        "label": "APA JARS",
        "url": "https://apastyle.apa.org/jars/index"
      },
      {
        "label": "TOP 2025",
        "url": "https://www.cos.io/initiatives/top-guidelines"
      }
    ],
    "questions": [
      {
        "ask": "What does the paper add, and what is its strongest contribution? Which prior study or argument is the closest comparison?",
        "where": "abstract, final introduction paragraphs and cited work",
        "find": "contribution"
      },
      {
        "ask": "Does the design support the central claim? Identify the exact result or argument behind it and one plausible alternative explanation.",
        "where": "abstract, main table or argument, conclusion",
        "find": "conclusion"
      },
      {
        "ask": "When applicable, how were participants protected? Check approval or exemption, consent, assent and safeguards against identification or pressure to participate.",
        "where": "ethics statement, recruitment and consent materials",
        "find": "ethics"
      },
      {
        "ask": "If a plan exists, was it registered before the relevant data or results were known? Compare dated versions, outcomes, exclusions and analyses. Are changes explained?",
        "where": "registration statement, protocol, analysis plan and amendment history",
        "find": "registration"
      },
      {
        "ask": "Which materials, data and code can be checked? Are versions, documentation and access conditions clear? Could controlled access or a synthetic example address legitimate restrictions?",
        "where": "availability statement, repository record, readme and codebook",
        "find": "availability"
      },
      {
        "ask": "Can you trace a central claim through the cited supplement? Record the file, page or table and any missing link, discrepancy or unavailable item.",
        "where": "in-text callouts, appendices and supplementary files",
        "find": "supplement"
      },
      {
        "ask": "Could funding, conflicts or sponsor involvement have influenced design, analysis or reporting? What information is needed to judge this?",
        "where": "declarations and funder role",
        "find": "funding"
      },
      {
        "ask": "Which populations, settings or situations fall outside the evidence? What concrete revision would make the conclusion proportionate?",
        "where": "limitations, implications and abstract",
        "find": "limitations"
      }
    ]
  },
  {
    "id": "quantitative",
    "label": "quantitative analysis",
    "sources": [
      {
        "label": "JARS–Quant",
        "url": "https://apastyle.apa.org/jars/quantitative"
      }
    ],
    "questions": [
      {
        "ask": "What quantity is being estimated, for whom and under which comparison? Does the model estimate that quantity on an interpretable scale?",
        "where": "hypotheses, model specification and results table",
        "find": "model"
      },
      {
        "ask": "Does the sample size rationale address the primary effect or desired precision, clustering and loss of observations?",
        "where": "sample planning, power analysis and participant flow",
        "find": "power"
      },
      {
        "ask": "How were exclusions, outliers and missing values handled? Which assumptions drive the result, and how sensitive is it to plausible alternatives?",
        "where": "data preparation, analytic sample and robustness appendix",
        "find": "missing"
      },
      {
        "ask": "Do model assumptions fit the outcome scale and dependence structure? Are uncertainty estimates appropriate for the sampling unit?",
        "where": "estimation, diagnostics and residual plots",
        "find": "estimation"
      },
      {
        "ask": "Can you reconcile the direction, magnitude, intervals and denominators across tables and text? How are multiple tests and exploratory analyses distinguished?",
        "where": "primary outcome table, footnotes and secondary analyses",
        "find": "confidence interval"
      }
    ]
  },
  {
    "id": "observational",
    "label": "observational & longitudinal",
    "sources": [
      {
        "label": "STROBE",
        "url": "https://www.strobe-statement.org/checklists/"
      },
      {
        "label": "JARS–Quant",
        "url": "https://apastyle.apa.org/jars/quantitative"
      }
    ],
    "questions": [
      {
        "ask": "How did participants enter the analysis? Could exposure and outcome both influence selection or retention?",
        "where": "sampling frame, eligibility and attrition by wave",
        "find": "participants"
      },
      {
        "ask": "Can the proposed cause precede the outcome? For a cross-sectional design, which reverse explanations remain possible?",
        "where": "measurement dates, study timeline and interpretation",
        "find": "baseline"
      },
      {
        "ask": "Why was each covariate included? Could adjustment remove part of the effect or introduce a spurious association?",
        "where": "causal rationale, adjustment sets and alternative models",
        "find": "adjusted"
      },
      {
        "ask": "For repeated measurements, does the model separate within-person change from between-person differences? Are timing and dropout addressed?",
        "where": "wave schedule, longitudinal model and missingness appendix",
        "find": "wave"
      },
      {
        "ask": "If mediation is claimed, what supports the ordering of variables and the absence of relevant confounding? Would an indirect association be a more defensible interpretation?",
        "where": "path diagram, sensitivity analysis and causal wording",
        "find": "indirect"
      }
    ]
  },
  {
    "id": "survey",
    "label": "survey research",
    "sources": [
      {
        "label": "CROSS",
        "url": "https://pubmed.ncbi.nlm.nih.gov/33886027/"
      },
      {
        "label": "JARS–Quant",
        "url": "https://apastyle.apa.org/jars/quantitative"
      }
    ],
    "questions": [
      {
        "ask": "Who could receive and complete the survey? How does coverage differ from the population the paper describes?",
        "where": "sampling frame, invitation channels and eligibility",
        "find": "recruitment"
      },
      {
        "ask": "Do item wording, order, translation and response options support the intended interpretation? What did piloting reveal?",
        "where": "full questionnaire, translations and pretest notes",
        "find": "questionnaire"
      },
      {
        "ask": "Can the response rate be reconstructed from invitations, eligibility, partial responses and exclusions? How were duplicates addressed?",
        "where": "disposition counts, flow diagram and platform settings",
        "find": "response rate"
      },
      {
        "ask": "How might nonresponse change the conclusion? If weights were applied, what population benchmarks and variance estimator were used?",
        "where": "respondent comparison, weighting and sensitivity tables",
        "find": "weight"
      }
    ]
  },
  {
    "id": "experiment",
    "label": "randomized experiments",
    "sources": [
      {
        "label": "CONSORT 2025",
        "url": "https://www.consort-spirit.org/published-statements"
      },
      {
        "label": "CONSORT-SPI",
        "url": "https://pubmed.ncbi.nlm.nih.gov/30060763/"
      },
      {
        "label": "JARS–Quant",
        "url": "https://apastyle.apa.org/jars/quantitative"
      }
    ],
    "questions": [
      {
        "ask": "Who generated, concealed and implemented the allocation? Could recruitment or assignment be predicted or influenced?",
        "where": "randomization procedure, recruitment timeline and protocol",
        "find": "allocation"
      },
      {
        "ask": "What actually differed between groups? Consider contact time, expectations, contamination and knowledge of assignment by outcome assessors.",
        "where": "intervention manual, comparator details and masking",
        "find": "control"
      },
      {
        "ask": "Do the assigned, treated, followed and analyzed counts reconcile by arm? How were deviations from assignment and missing outcomes handled?",
        "where": "flow diagram, analysis sets and sensitivity checks",
        "find": "flow"
      },
      {
        "ask": "Do the primary outcome, time point and comparison match the plan? What does the interval imply about meaningful benefits and harms?",
        "where": "registration record, primary results and adverse outcomes",
        "find": "primary outcome"
      },
      {
        "ask": "What evidence supports a claimed subgroup difference? Check the interaction estimate and the number of subgroup analyses attempted.",
        "where": "subgroup table, protocol and interactions",
        "find": "interaction"
      }
    ]
  },
  {
    "id": "education",
    "label": "educational interventions & quasi-experiments",
    "sources": [
      {
        "label": "WWC handbook 5.0",
        "url": "https://ies.ed.gov/ncee/wwc/Handbooks"
      },
      {
        "label": "JARS–Quant",
        "url": "https://apastyle.apa.org/jars/quantitative"
      }
    ],
    "questions": [
      {
        "ask": "At which level were units recruited, assigned and analyzed? Could a single school, teacher or cohort explain a condition difference?",
        "where": "school and classroom counts, allocation and sampling diagram",
        "find": "classroom"
      },
      {
        "ask": "How comparable were groups at entry and after attrition? Check baseline achievement, selection rules and differential loss.",
        "where": "baseline table, matching diagnostics and final sample",
        "find": "baseline"
      },
      {
        "ask": "What identifies the effect? For a cutoff, check manipulation and continuity. For changes over time, check prior trends and competing events.",
        "where": "assignment rule, pre-intervention plots and sensitivity analyses",
        "find": "treatment"
      },
      {
        "ask": "Did students receive the intended program? What did the comparison group receive, and could staff or materials cross conditions?",
        "where": "lesson plans, attendance and implementation logs",
        "find": "fidelity"
      },
      {
        "ask": "Could teaching to the test account for gains? Compare curriculum-aligned tasks with independent measures and longer-term outcomes.",
        "where": "assessment appendix, scoring rules and follow-up",
        "find": "assessment"
      },
      {
        "ask": "Do standard errors and degrees of freedom reflect the number of independent classrooms or schools, especially with few clusters?",
        "where": "multilevel model, cluster counts and uncertainty estimates",
        "find": "cluster"
      }
    ]
  },
  {
    "id": "singlecase",
    "label": "single-case experiments",
    "sources": [
      {
        "label": "SCRIBE 2016",
        "url": "https://pubmed.ncbi.nlm.nih.gov/27268573/"
      },
      {
        "label": "WWC handbook 5.0",
        "url": "https://ies.ed.gov/ncee/wwc/Handbooks"
      }
    ],
    "questions": [
      {
        "ask": "How were cases selected, behaviors defined and repeated observations checked for consistency?",
        "where": "case profiles, coding protocol and observer agreement",
        "find": "agreement"
      },
      {
        "ask": "What determined phase changes? Did timing, replication or reversals help distinguish the intervention from maturation or external events?",
        "where": "phase rules, sequence diagram and baseline series",
        "find": "baseline"
      },
      {
        "ask": "Do individual trajectories show changes in level, trend, variability, overlap and immediacy at the relevant transitions?",
        "where": "raw time series, axes, missing sessions and phase boundaries",
        "find": "phase"
      },
      {
        "ask": "Are the visual and numerical conclusions compatible across cases? Which effects persisted or transferred to another setting?",
        "where": "case results, effect estimates and follow-up data",
        "find": "maintenance"
      }
    ]
  },
  {
    "id": "psychometrics",
    "label": "measurement & psychometrics",
    "sources": [
      {
        "label": "AERA · APA · NCME testing standards",
        "url": "https://www.testingstandards.net/open-access-files.html"
      },
      {
        "label": "JARS–Quant",
        "url": "https://apastyle.apa.org/jars/quantitative"
      }
    ],
    "questions": [
      {
        "ask": "Which interpretation of the score is intended, for whom and for what decision? Does item content cover the construct at the relevant ages and language levels?",
        "where": "construct definition, item pool, expert review and interviews",
        "find": "validity"
      },
      {
        "ask": "How were items selected or translated? Were item changes or model revisions checked on independent data?",
        "where": "item selection, adaptation protocol and validation sample",
        "find": "item"
      },
      {
        "ask": "Does the estimator fit the response categories? Compare plausible factor structures, loadings, residual dependence and reasons for modifications.",
        "where": "factor tables, fit indices and model syntax",
        "find": "factor"
      },
      {
        "ask": "Is precision adequate for the intended use, especially near a selection threshold? Does the reliability estimate address the relevant source of error?",
        "where": "reliability estimates, information curves and score intervals",
        "find": "reliability"
      },
      {
        "ask": "If groups or occasions are compared, what evidence supports comparability at the level required for that comparison? Inspect noninvariant items and their impact.",
        "where": "measurement invariance, item functioning and sensitivity tests",
        "find": "invariance"
      },
      {
        "ask": "What external evidence supports the intended interpretation? For classification, consider local base rates, misclassification and consequences for different groups.",
        "where": "criterion relationships, cut scores and fairness analyses",
        "find": "criterion"
      }
    ]
  },
  {
    "id": "qualitative",
    "label": "qualitative inquiry",
    "sources": [
      {
        "label": "JARS–Qual",
        "url": "https://apastyle.apa.org/jars/qualitative"
      },
      {
        "label": "SRQR",
        "url": "https://pubmed.ncbi.nlm.nih.gov/24979285/"
      }
    ],
    "questions": [
      {
        "ask": "How do the question, research tradition and analytic approach fit together? What kind of claim does that approach support?",
        "where": "research rationale, approach and context",
        "find": "approach"
      },
      {
        "ask": "Whose perspectives were included or excluded? Is the stopping rationale coherent with the sampling strategy and aim?",
        "where": "recruitment, setting and sample justification",
        "find": "sampling"
      },
      {
        "ask": "How might researcher roles, language or prior relationships shape the material and interpretation?",
        "where": "positionality, interview guide and translation process",
        "find": "reflexivity"
      },
      {
        "ask": "Can you follow a specific account or observation into the interpretation? Which analytic choices, divergent cases or rival readings matter?",
        "where": "worked analytic example, field notes, coding appendix and excerpts",
        "find": "analysis"
      },
      {
        "ask": "What makes the interpretation credible within the chosen tradition? Do quotations preserve context and confidentiality, and where might findings transfer?",
        "where": "findings, participant descriptions and discussion",
        "find": "findings"
      }
    ]
  },
  {
    "id": "mixed",
    "label": "mixed methods",
    "sources": [
      {
        "label": "JARS–Mixed",
        "url": "https://apastyle.apa.org/jars/mixed-methods"
      },
      {
        "label": "JARS–Qual",
        "url": "https://apastyle.apa.org/jars/qualitative"
      },
      {
        "label": "JARS–Quant",
        "url": "https://apastyle.apa.org/jars/quantitative"
      }
    ],
    "questions": [
      {
        "ask": "What question requires the two strands together? What is their sequence and relative priority?",
        "where": "design rationale, research questions and study diagram",
        "find": "mixed methods"
      },
      {
        "ask": "How do samples, measures and timelines connect? If one strand informed the next, what changed as a result?",
        "where": "sampling diagram, instrument development and interview guide",
        "find": "sampling"
      },
      {
        "ask": "Is each strand supported by its own evidence? Trace one joint claim back to the corresponding quantitative result and qualitative material.",
        "where": "joint display, results and supporting excerpts",
        "find": "integration"
      },
      {
        "ask": "How are conflicting or unmatched findings handled? Which conclusion becomes possible only after combining the two strands?",
        "where": "integrated discussion, exceptions and overall inference",
        "find": "discussion"
      }
    ]
  },
  {
    "id": "synthesis",
    "label": "systematic review & meta-analysis",
    "sources": [
      {
        "label": "PRISMA 2020",
        "url": "https://www.prisma-statement.org/prisma-2020"
      },
      {
        "label": "Cochrane · meta-analysis",
        "url": "https://www.cochrane.org/authors/handbooks-and-manuals/handbook/current/chapter-10"
      }
    ],
    "questions": [
      {
        "ask": "Do the eligibility criteria follow from the review question? Which decisions changed after the protocol, and why?",
        "where": "registered protocol, inclusion criteria and amendments",
        "find": "eligibility"
      },
      {
        "ask": "Could another reviewer reproduce each search? Check databases, dates, complete strings, language limits and coverage of unpublished work.",
        "where": "search appendix, registry searches and final update date",
        "find": "search strategy"
      },
      {
        "ask": "Do counts reconcile from retrieval to inclusion? How were disagreements, exclusions and duplicate reports of the same sample handled?",
        "where": "flow diagram, exclusion list and extraction form",
        "find": "screening"
      },
      {
        "ask": "Does the appraisal address biases relevant to each design and outcome? How did those judgments affect the synthesis?",
        "where": "risk-of-bias table, rationale and sensitivity analysis",
        "find": "risk of bias"
      },
      {
        "ask": "If estimates were pooled, are measures comparable and effect directions consistent? How were multiple outcomes or overlapping samples handled?",
        "where": "effect coding, variance calculations, analysis script and forest plot",
        "find": "effect size"
      },
      {
        "ask": "How do heterogeneity, missing results and uncertainty affect the conclusion? For narrative synthesis, is the grouping rationale clear and evidence weighted appropriately?",
        "where": "subgroup analyses, sensitivity results and certainty assessment",
        "find": "heterogeneity"
      }
    ]
  },
  {
    "id": "prediction",
    "label": "prediction & machine learning",
    "sources": [
      {
        "label": "TRIPOD+AI · clinical prediction",
        "url": "https://www.tripod-statement.org/content_resources_tx/downloads/"
      },
      {
        "label": "JARS–Quant",
        "url": "https://apastyle.apa.org/jars/quantitative"
      }
    ],
    "questions": [
      {
        "ask": "What outcome is predicted, at what point and for which decision? Would every input actually be available then?",
        "where": "target definition, prediction horizon and feature dictionary",
        "find": "predictors"
      },
      {
        "ask": "Could the same person, classroom or future information appear on both sides of a split? Were preprocessing and tuning confined to training folds?",
        "where": "split logic, preprocessing pipeline and validation code",
        "find": "validation"
      },
      {
        "ask": "Does the model outperform an appropriate simple baseline on unseen data? Check uncertainty and metrics suited to the outcome, including calibration for probabilities.",
        "where": "test set, calibration plots and performance tables",
        "find": "performance"
      },
      {
        "ask": "How robust are errors across groups, settings and times? Are claims about new populations justified by the validation sample?",
        "where": "external evaluation, subgroup counts and error analysis",
        "find": "external"
      },
      {
        "ask": "Could a reader reconstruct the fitted prediction rule? Are thresholds, model versions and the costs of errors explained?",
        "where": "model specification, repository and decision rule",
        "find": "threshold"
      }
    ]
  },
  {
    "id": "theory",
    "label": "conceptual & theoretical work",
    "sources": [
      {
        "label": "AERA · humanities-oriented inquiry",
        "url": "https://journals.sagepub.com/doi/10.3102/0013189X09341833"
      }
    ],
    "questions": [
      {
        "ask": "What is the central proposition? Which concepts are new, and which rework established ideas?",
        "where": "definitions, opening argument and conceptual diagram",
        "find": "theory"
      },
      {
        "ask": "How were sources or examples chosen? Which relevant traditions, contexts or competing positions might change the argument?",
        "where": "scope, source selection, citations and historical context",
        "find": "literature"
      },
      {
        "ask": "Can the conclusion be derived from the premises? Identify an unstated assumption, counterexample or alternative reading and assess how it is handled.",
        "where": "argument transitions, examples and counterarguments",
        "find": "argument"
      },
      {
        "ask": "Where does the proposed account apply or break down? Which implications follow from the reasoning, and which require further evidence?",
        "where": "scope conditions, implications and conclusion",
        "find": "implications"
      }
    ]
  },
  {
    "id": "methods",
    "label": "new methods & simulations",
    "sources": [
      {
        "label": "ADEMP · simulation studies",
        "url": "https://pubmed.ncbi.nlm.nih.gov/30652356/"
      },
      {
        "label": "JARS–Quant",
        "url": "https://apastyle.apa.org/jars/quantitative"
      }
    ],
    "questions": [
      {
        "ask": "Which problem does the method solve, what is the target quantity, and under what assumptions is it identifiable?",
        "where": "aims, mathematical specification and assumptions",
        "find": "estimand"
      },
      {
        "ask": "Are alternatives implemented and tuned fairly? Could differences in information, defaults or computational resources drive the comparison?",
        "where": "benchmark implementations, tuning parameters and code",
        "find": "comparison"
      },
      {
        "ask": "Do scenarios include realistic data and conditions that challenge the proposed method? Check how parameter values and dependence were chosen.",
        "where": "data generation, parameter grid and scenario rationale",
        "find": "simulation"
      },
      {
        "ask": "Do performance measures capture the stated goal? How large is Monte Carlo uncertainty relative to the reported differences?",
        "where": "replication counts, bias, coverage and error estimates",
        "find": "Monte Carlo"
      },
      {
        "ask": "What happens when estimation fails? Are convergence failures included in denominators, and are seeds, software versions and examples sufficient to reproduce results?",
        "where": "failure logs, appendix and reproducibility instructions",
        "find": "convergence"
      }
    ]
  }
];
