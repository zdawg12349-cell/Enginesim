--!strict
-- Roblox asset ids of the packed audio files in assets/audio.
--
-- Every sound in the game is synthesised by tools/audio/synth.py; Roblox
-- only plays uploaded audio, so the three packs must be uploaded once to
-- the account or group that owns the experience:
--   python3 tools/audio/upload_audio.py --user-id <id>   (Open Cloud)
-- or upload the .ogg files in Studio (Asset Manager > Bulk Import) and
-- paste the ids below. See docs/AUDIO.md.
--
-- An empty id means "not uploaded yet": the game runs silently (no
-- engine audio) and says so once in the output. Ids are never guessed.

return {
	engines_gasoline = "",
	engines_diesel = "",
	effects = "",
}
