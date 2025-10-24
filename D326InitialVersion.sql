
-- Part B

CREATE OR REPLACE FUNCTION active_label(_active INTEGER)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
RETURNS NULL ON NULL INPUT
AS $$
BEGIN
  IF _active = 1 THEN
    RETURN 'Active';
  ELSIF _active = 0 THEN
    RETURN 'Inactive';
  ELSE
    RETURN 'Unknown';
  END IF;
END;
$$;

-- Example Usage:

SELECT 
    customer_id,
    first_name,
    last_name,   
    active_label(active) AS active_status  
FROM customer;




-- Part C
CREATE SCHEMA IF NOT EXISTS report;


-- Detailed table: transaction-level facts 

DROP TABLE IF EXISTS report.rpt_detailed_category_region CASCADE;

CREATE TABLE report.rpt_detailed_category_region AS
SELECT
    r.rental_id,
    r.rental_date::date                          AS rental_date,
    c.customer_id,
    (c.first_name || ' ' || c.last_name)         AS customer_name,
    active_label(c.active)                       AS customer_active_label, 
    ci.city                                      AS city,
    co.country                                   AS country,
    f.film_id,
    f.title                                      AS film_title,
    cat.name                                     AS category_name,
    p.amount                                     AS payment_amount
FROM rental r
JOIN payment p         ON p.rental_id     = r.rental_id
JOIN customer c        ON c.customer_id   = r.customer_id
JOIN address a         ON a.address_id    = c.address_id
JOIN city ci           ON ci.city_id      = a.city_id
JOIN country co        ON co.country_id   = ci.country_id
JOIN inventory i       ON i.inventory_id  = r.inventory_id
JOIN film f            ON f.film_id       = i.film_id
JOIN film_category fc  ON fc.film_id      = f.film_id
JOIN category cat      ON cat.category_id = fc.category_id
WHERE p.amount IS NOT NULL;

-- Summary table: aggregated metrics 

DROP TABLE IF EXISTS report.rpt_summary_category_region CASCADE;

CREATE TABLE report.rpt_summary_category_region AS
SELECT
    category_name,
    city,
    country,
    SUM(payment_amount)                       AS total_revenue,
    COUNT(DISTINCT rental_id)                 AS rental_count,
    AVG(payment_amount)                       AS avg_revenue_per_rental
FROM report.rpt_detailed_category_region
GROUP BY category_name, city, country;




-- D

SELECT
    r.rental_id,
    r.rental_date::date                  AS rental_date,
    c.customer_id,
    (c.first_name || ' ' || c.last_name) AS customer_name,
    active_label(c.active)               AS customer_active_label,  -- 0/1 → Inactive/Active
    ci.city                              AS city,
    co.country                           AS country,
    f.film_id,
    f.title                              AS film_title,
    cat.name                             AS category_name,
    p.amount                             AS payment_amount
FROM rental r
JOIN payment p         ON p.rental_id     = r.rental_id           -- revenue for the rental
JOIN customer c        ON c.customer_id   = r.customer_id
JOIN address a         ON a.address_id    = c.address_id
JOIN city ci           ON ci.city_id      = a.city_id
JOIN country co        ON co.country_id   = ci.country_id
JOIN inventory i       ON i.inventory_id  = r.inventory_id
JOIN film f            ON f.film_id       = i.film_id
JOIN film_category fc  ON fc.film_id      = f.film_id
JOIN category cat      ON cat.category_id = fc.category_id
WHERE p.amount IS NOT NULL

ORDER BY r.rental_date, r.rental_id;




-- E

-- 1. Create the trigger function
CREATE OR REPLACE FUNCTION report.update_summary_after_insert()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  -- If the category/city/country combo already exists, update it
  UPDATE report.rpt_summary_category_region
  SET total_revenue = total_revenue + NEW.payment_amount,
      rental_count = rental_count + 1,
      avg_revenue_per_rental =
        ( (total_revenue + NEW.payment_amount)::NUMERIC ) /
        ( (rental_count + 1)::NUMERIC )
  WHERE category_name = NEW.category_name
    AND city = NEW.city
    AND country = NEW.country;

  -- If no row was updated, insert a new one
  IF NOT FOUND THEN
    INSERT INTO report.rpt_summary_category_region (
        category_name, city, country, total_revenue, rental_count, avg_revenue_per_rental
    ) VALUES (
        NEW.category_name, NEW.city, NEW.country,
        NEW.payment_amount, 1, NEW.payment_amount
    );
  END IF;

  RETURN NEW;
END;
$$;

-- 2. Create the trigger on the detailed table
DROP TRIGGER IF EXISTS trg_update_summary_after_insert
ON report.rpt_detailed_category_region;

CREATE TRIGGER trg_update_summary_after_insert
AFTER INSERT ON report.rpt_detailed_category_region
FOR EACH ROW
EXECUTE FUNCTION report.update_summary_after_insert();




-- F

CREATE SCHEMA IF NOT EXISTS report;

CREATE OR REPLACE PROCEDURE report.refresh_category_region_report(
    IN p_start_ts TIMESTAMP WITHOUT TIME ZONE DEFAULT NULL,
    IN p_end_ts   TIMESTAMP WITHOUT TIME ZONE DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
  v_trigger_exists BOOLEAN;
BEGIN
  -- Detect the row-level incremental trigger and disable it during bulk load
  SELECT EXISTS (
    SELECT 1
    FROM pg_trigger t
    JOIN pg_class   c  ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE t.tgname   = 'trg_update_summary_after_insert'
      AND n.nspname  = 'report'
      AND c.relname  = 'rpt_detailed_category_region'
  ) INTO v_trigger_exists;

  IF v_trigger_exists THEN
    EXECUTE 'ALTER TABLE report.rpt_detailed_category_region DISABLE TRIGGER trg_update_summary_after_insert';
  END IF;

  -- Clear existing data (summary first to honor FK/logic assumptions)
  TRUNCATE TABLE report.rpt_summary_category_region;
  TRUNCATE TABLE report.rpt_detailed_category_region;

  
  -- Rebuild DETAILED (Part D)
  
  INSERT INTO report.rpt_detailed_category_region (
      rental_id, rental_date, customer_id, customer_name, customer_active_label,
      city, country, film_id, film_title, category_name, payment_amount
  )
  SELECT
      r.rental_id,
      r.rental_date::date                          AS rental_date,
      c.customer_id,
      (c.first_name || ' ' || c.last_name)         AS customer_name,
      active_label(c.active)                       AS customer_active_label,  -- 0/1 → label
      ci.city                                      AS city,
      co.country                                   AS country,
      f.film_id,
      f.title                                      AS film_title,
      cat.name                                     AS category_name,
      p.amount                                     AS payment_amount
  FROM rental r
  JOIN payment p         ON p.rental_id     = r.rental_id
  JOIN customer c        ON c.customer_id   = r.customer_id
  JOIN address a         ON a.address_id    = c.address_id
  JOIN city ci           ON ci.city_id      = a.city_id
  JOIN country co        ON co.country_id   = ci.country_id
  JOIN inventory i       ON i.inventory_id  = r.inventory_id
  JOIN film f            ON f.film_id       = i.film_id
  JOIN film_category fc  ON fc.film_id      = f.film_id
  JOIN category cat      ON cat.category_id = fc.category_id
  WHERE p.amount IS NOT NULL
    AND (p_start_ts IS NULL OR r.rental_date >= p_start_ts)
    AND (p_end_ts   IS NULL OR r.rental_date <  p_end_ts);

  
  -- Rebuild SUMMARY
  
  INSERT INTO report.rpt_summary_category_region (
      category_name, city, country,
      total_revenue, rental_count, avg_revenue_per_rental
  )
  SELECT
      category_name,
      city,
      country,
      SUM(payment_amount)                       AS total_revenue,
      COUNT(DISTINCT rental_id)                 AS rental_count,
      AVG(payment_amount)                       AS avg_revenue_per_rental
  FROM report.rpt_detailed_category_region
  GROUP BY category_name, city, country;

  -- Re-enable the incremental trigger (if it existed)
  IF v_trigger_exists THEN
    EXECUTE 'ALTER TABLE report.rpt_detailed_category_region ENABLE TRIGGER trg_update_summary_after_insert';
  END IF;
END;
$$;

-- Example calls:
-- CALL report.refresh_category_region_report();
-- CALL report.refresh_category_region_report('2005-07-01', '2005-08-01');

SELECT * FROM report.rpt_detailed_category_region LIMIT 5;




