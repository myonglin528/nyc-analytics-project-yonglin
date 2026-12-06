WITH stg_311 AS (
    SELECT * FROM {{ ref('stg_311_requests') }}
),

dim_dates AS (
    SELECT * FROM {{ ref('dim_dates') }}
),

dim_time AS (
    SELECT * FROM {{ ref('dim_time') }}
),

dim_agency AS (
    SELECT * FROM {{ ref('dim_agency') }}
),

dim_precinct AS (
    SELECT * FROM {{ ref('dim_precinct') }}
),

dim_complaint_types AS (
    SELECT * FROM {{ ref('dim_complaint_types') }}
),

dim_locations AS (
    SELECT * FROM {{ ref('dim_locations') }}
),

-- Derive the natural keys needed to join to dimensions
stg_prepped AS (
    SELECT
        *,

        -- Standardize precinct number
        SAFE_CAST(
            TRIM(REPLACE(police_precinct, 'Precinct', ''))
            AS INT64
        ) AS precinct_number,

        -- Standardize agency name
        CASE
            WHEN TRIM(agency_name) = 'New York City Police Department'
                THEN 'POLICE DEPARTMENT'
            ELSE TRIM(agency_name)
        END AS standardized_agency_name

    FROM stg_311
),

-- Build initial CTE for fact table
fact AS (

    SELECT
        -- Fact's own surrogate key, from the grain
        {{ dbt_utils.generate_surrogate_key([
            's.unique_key'
        ]) }} AS complaint_fact_key,

        -- Degenerate dimension / business identifier
        s.unique_key,

        -- Foreign keys obtained from dimension tables
        COALESCE(created_d.date_key, '-1') AS created_date_key,
        COALESCE(closed_d.date_key, '-1') AS closed_date_key,
        COALESCE(t.time_key, '-1') AS created_time_key,
        COALESCE(ag.agency_key, '-1') AS agency_key,
        COALESCE(p.precinct_key, '-1') AS precinct_key,
        COALESCE(ct.complaint_type_key, '-1') AS complaint_type_key,
        COALESCE(l.location_key, '-1') AS location_key,

        -- Request attributes from staging
        s.channel_type,
        s.status AS request_status,
        s.vehicle_type,

        -- Measure: number of days to close a request
        CASE
            WHEN s.closed_date IS NOT NULL
             AND s.closed_date >= s.created_date
            THEN DATE_DIFF(
                DATE(s.closed_date),
                DATE(s.created_date),
                DAY
            )
            ELSE NULL
        END AS days_to_close

    FROM stg_prepped s

    -- Left joins preserve all rows from staging
    -- Join on the attributes that make up the dimension keys

    LEFT JOIN dim_dates created_d
        ON CAST(s.created_date AS DATE) = created_d.full_date

    LEFT JOIN dim_dates closed_d
        ON CAST(s.closed_date AS DATE) = closed_d.full_date

    LEFT JOIN dim_time t
        ON EXTRACT(HOUR FROM s.created_date) = t.hour

    LEFT JOIN dim_agency ag
        ON s.standardized_agency_name = ag.agency_name

    LEFT JOIN dim_precinct p
        ON s.borough = p.borough
        AND s.precinct_number = p.police_precinct

    LEFT JOIN dim_complaint_types ct
        ON s.complaint_type = ct.complaint_type
        AND s.descriptor IS NOT DISTINCT FROM ct.descriptor

    -- Single equality comparison for location attributes
    LEFT JOIN dim_locations l
        ON TO_JSON_STRING(STRUCT(
            s.location_type,
            s.incident_address,
            s.incident_zip,
            s.street_name,
            s.city,
            s.borough
        )) = TO_JSON_STRING(STRUCT(
            l.location_type,
            l.incident_address,
            l.incident_zip,
            l.street_name,
            l.city,
            l.borough
        ))

)

SELECT * FROM fact