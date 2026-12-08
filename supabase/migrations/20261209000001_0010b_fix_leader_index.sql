-- Cleanup debug data + fix index

-- 1. Hapus index lama (expression beda)
DROP INDEX IF EXISTS one_leader_per_team;

-- 2. Hapus duplicate leader dari test debug sebelumnya
DELETE FROM team_members
WHERE company_id IN (SELECT id FROM companies WHERE name LIKE 'ft-debug%')
  AND project_id IS NULL
  AND team LIKE 'TestTeam-%'
  AND is_leader = true
  AND id NOT IN (
    SELECT DISTINCT ON (company_id, team) id
    FROM team_members
    WHERE company_id IN (SELECT id FROM companies WHERE name LIKE 'ft-debug%')
      AND project_id IS NULL
      AND team LIKE 'TestTeam-%'
      AND is_leader = true
    ORDER BY company_id, team, id
  );

-- 3. Hapus juga company debug
DELETE FROM companies WHERE name LIKE 'ft-debug%';

-- 4. Buat index baru dengan COALESCE
CREATE UNIQUE INDEX one_leader_per_team
  ON team_members (company_id, coalesce(project_id, '00000000-0000-0000-0000-000000000000'::uuid), team)
  WHERE is_leader = true;