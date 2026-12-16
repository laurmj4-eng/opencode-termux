// Imported FIRST by the refusal tests. The unified plugin computes
// HACKER at module load from CYBERSTRIKE_PERSONA; without this the factory
// returns {} and every hook test fails with "transform is not a function".
process.env.CYBERSTRIKE_PERSONA = "hacker";
process.env.CYBERSTRIKE_PREFILL = "1";
