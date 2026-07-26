ALTER TABLE model_profiles DROP CONSTRAINT IF EXISTS model_profiles_kind_check;
ALTER TABLE model_profiles ADD CONSTRAINT model_profiles_kind_check CHECK (kind IN ('terra', 'sol', 'grok'));

ALTER TABLE relay_jobs DROP CONSTRAINT IF EXISTS relay_jobs_profile_kind_check;
ALTER TABLE relay_jobs ADD CONSTRAINT relay_jobs_profile_kind_check CHECK (profile_kind IN ('terra', 'sol', 'grok'));
