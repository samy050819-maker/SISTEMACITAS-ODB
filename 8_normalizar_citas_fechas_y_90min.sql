-- =============================================================================
-- 8_normalizar_citas_fechas_y_90min.sql
-- Normaliza los datos existentes en TBL_CITAS y TBL_AGENDAS_MEDICOS para:
--   1. Garantizar que todas las citas cerradas/históricas (503 Atendida,
--      504 Cancelada, 505 No asistió) tengan fecha <= 2026-12-01.
--   2. Consolidar bloques de agenda de 30 min en bloques diarios continuos
--      compatibles con citas de 90 minutos.
--   3. Ajustar todas las citas de TBL_CITAS a una duración exacta de 90 minutos
--      sin solapamientos en citas activas (501 Programada, 502 Confirmada).
-- =============================================================================

-- 1. Desplazar 30 días hacia atrás las citas cerradas con fecha > 2026-12-01
UPDATE SISTEMACITASMEDICAS.TBL_CITAS
SET FECHA_HORA_INICIO = FECHA_HORA_INICIO - INTERVAL '30' DAY,
    FECHA_HORA_FIN    = FECHA_HORA_FIN    - INTERVAL '30' DAY,
    FECHA_REGISTRO    = CASE
                            WHEN TRUNC(FECHA_REGISTRO) > DATE '2026-12-01'
                            THEN FECHA_REGISTRO - 30
                            ELSE FECHA_REGISTRO
                        END
WHERE ID_ESTADO IN (503, 504, 505)
  AND TRUNC(FECHA_HORA_INICIO) > DATE '2026-12-01';

-- 2. Consolidar bloques de agenda activos (401/402) por médico y día, y
--    normalizar citas activas (501/502) en franjas secuenciales de 90 minutos
DECLARE
    v_keep_agenda   NUMBER(8);
    v_day_start     TIMESTAMP(6);
    v_day_end       TIMESTAMP(6);
    v_slot_idx      NUMBER;
    v_slot_ini      TIMESTAMP(6);
    v_slot_fin      TIMESTAMP(6);
BEGIN
    -- A) Consolidar bloques activos (401, 402) por (ID_MEDICO, día)
    FOR grp IN (
        SELECT ID_MEDICO,
               TRUNC(FECHA_HORA_INICIO) AS DIA,
               MIN(ID_AGENDA)           AS KEEP_ID,
               MIN(FECHA_HORA_INICIO)   AS MIN_INI,
               MAX(FECHA_HORA_FIN)      AS MAX_FIN,
               COUNT(*)                 AS CNT
        FROM SISTEMACITASMEDICAS.TBL_AGENDAS_MEDICOS
        WHERE ID_ESTADO IN (401, 402)
        GROUP BY ID_MEDICO, TRUNC(FECHA_HORA_INICIO)
    ) LOOP
        v_keep_agenda := grp.KEEP_ID;
        v_day_start   := grp.MIN_INI;
        v_day_end     := GREATEST(grp.MAX_FIN, grp.MIN_INI + INTERVAL '270' MINUTE); -- mínimo 3 cupos de 90 min

        -- Reasignar citas que apuntaban a otros bloques del mismo médico y día
        UPDATE SISTEMACITASMEDICAS.TBL_CITAS
        SET ID_AGENDA = v_keep_agenda
        WHERE ID_MEDICO = grp.ID_MEDICO
          AND TRUNC(FECHA_HORA_INICIO) = grp.DIA
          AND ID_AGENDA IN (
              SELECT ID_AGENDA
              FROM SISTEMACITASMEDICAS.TBL_AGENDAS_MEDICOS
              WHERE ID_MEDICO = grp.ID_MEDICO
                AND TRUNC(FECHA_HORA_INICIO) = grp.DIA
                AND ID_ESTADO IN (401, 402)
                AND ID_AGENDA <> v_keep_agenda
          );

        -- Actualizar bloque principal
        UPDATE SISTEMACITASMEDICAS.TBL_AGENDAS_MEDICOS
        SET FECHA_HORA_INICIO = v_day_start,
            FECHA_HORA_FIN    = v_day_end,
            ID_ESTADO         = 401
        WHERE ID_AGENDA = v_keep_agenda;

        -- Eliminar bloques redundantes del mismo día
        DELETE FROM SISTEMACITASMEDICAS.TBL_AGENDAS_MEDICOS
        WHERE ID_MEDICO = grp.ID_MEDICO
          AND TRUNC(FECHA_HORA_INICIO) = grp.DIA
          AND ID_ESTADO IN (401, 402)
          AND ID_AGENDA <> v_keep_agenda
          AND NOT EXISTS (
              SELECT 1 FROM SISTEMACITASMEDICAS.TBL_CITAS c
              WHERE c.ID_AGENDA = TBL_AGENDAS_MEDICOS.ID_AGENDA
          );
    END LOOP;

    -- B) Reacomodar citas activas (501, 502) en franjas secuenciales de 90 min sin solapamiento
    FOR med_dia IN (
        SELECT DISTINCT ID_MEDICO, TRUNC(FECHA_HORA_INICIO) AS DIA
        FROM SISTEMACITASMEDICAS.TBL_CITAS
        WHERE ID_ESTADO IN (501, 502)
    ) LOOP
        v_slot_idx := 0;
        v_day_start := TO_TIMESTAMP(TO_CHAR(med_dia.DIA, 'YYYY-MM-DD') || ' 08:00:00', 'YYYY-MM-DD HH24:MI:SS');

        FOR c IN (
            SELECT ID_CITA, ID_AGENDA
            FROM SISTEMACITASMEDICAS.TBL_CITAS
            WHERE ID_MEDICO = med_dia.ID_MEDICO
              AND TRUNC(FECHA_HORA_INICIO) = med_dia.DIA
              AND ID_ESTADO IN (501, 502)
            ORDER BY FECHA_HORA_INICIO, ID_CITA
        ) LOOP
            v_slot_ini := v_day_start + NUMTODSINTERVAL(v_slot_idx * 90, 'MINUTE');
            v_slot_fin := v_slot_ini + INTERVAL '90' MINUTE;

            UPDATE SISTEMACITASMEDICAS.TBL_CITAS
            SET FECHA_HORA_INICIO = v_slot_ini,
                FECHA_HORA_FIN    = v_slot_fin
            WHERE ID_CITA = c.ID_CITA;

            -- Asegurar que el bloque de agenda cubra este horario + al menos un cupo libre si es posible
            IF c.ID_AGENDA IS NOT NULL THEN
                UPDATE SISTEMACITASMEDICAS.TBL_AGENDAS_MEDICOS
                SET FECHA_HORA_INICIO = LEAST(FECHA_HORA_INICIO, v_slot_ini),
                    FECHA_HORA_FIN    = GREATEST(FECHA_HORA_FIN, v_slot_fin)
                WHERE ID_AGENDA = c.ID_AGENDA;
            END IF;

            v_slot_idx := v_slot_idx + 1;
        END LOOP;
    END LOOP;

    -- C) Normalizar duración de citas cerradas (503, 504, 505) a 90 minutos
    UPDATE SISTEMACITASMEDICAS.TBL_CITAS
    SET FECHA_HORA_FIN = FECHA_HORA_INICIO + INTERVAL '90' MINUTE
    WHERE ID_ESTADO IN (503, 504, 505);

    COMMIT;
END;
/
