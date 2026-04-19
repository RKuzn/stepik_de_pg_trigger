--2026-04-18
--триггеры, логирование изменений в таблице, экспорт csv по расписанию

drop table if exists users;
CREATE TABLE users (
    id SERIAL PRIMARY KEY,
    name TEXT,
    email TEXT,
    role TEXT,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

drop table if exists users_audit;
CREATE TABLE users_audit (
    id SERIAL PRIMARY KEY,
    user_id INTEGER,
    changed_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    changed_by TEXT,
    field_changed TEXT,
    old_value TEXT,
    new_value TEXT
);


--1. Создайте функцию логирования изменений по трем полям.
create or replace function log_user_update()
returns trigger as $$
begin
	--изменилось поле name
	if old.name is distinct from new.name then
		insert into users_audit (user_id, changed_by, field_changed, old_value, new_value)		
		select old.id, current_user, 'name', old.name, new.name;
	end if;

	--изменилось поле email
	if old.email is distinct from new.email then
		insert into users_audit (user_id, changed_by, field_changed, old_value, new_value)		
		select old.id, current_user, 'email', old.email, new.email;
	end if;
	
	--изменилось поле role
	if old.role is distinct from new.role then
		insert into users_audit (user_id, changed_by, field_changed, old_value, new_value)		
		select old.id, current_user, 'role', old.role, new.role;
	end if;
	
	--обновить updated_at в исходной таблице
	new.updated_at = now();
 
	return new;
end;
$$ language plpgsql;


--2. Создайте trigger на таблицу users.
create trigger trigger_log_user_update
before update on users
for each row
execute function log_user_update();


insert into users(name, email, role)
values ('ivan', 'ivan@gmail.com', 'qa'),
('gosha', 'gosha@msk.net', 'jora')


update users 
  set name = 'ivan2',
  email = 'ivan2@gmail.com'
  where name = 'ivan';


select * from users;
select * from users_audit;


--3. Установите расширение pg_cron.
create extension if not exists pg_cron;


--4. Создайте функцию, которая будет доставать только свежие данные (за вчерашний день) 
--и будет сохранять их в образе Docker по пути /tmp/users_audit_export_, а далее указываете ту дату, за который этот csv был создан.
--COPY (SELECT * FROM your_table_name) TO '/var/lib/postgresql/data/export_static.csv' WITH CSV HEADER;  --пример команды без динамики

create or replace function export_users_audit(file_path text)
returns void as $main$
begin
	--execute format('copy (select * from users_audit where changed_at > now() - interval ''1 day'') to %L with csv header', file_path);  если внутри запроса есть кавычки, то проще через именнованные $$
	--если нужен ТОЛЬКО вчерашний день, поменять условие: where changed_at >= date_trunc('day', NOW() - interval '1 day') and changed_at < date_trunc('day', NOW())
	execute format(
		$body$copy (select * from users_audit where changed_at > now() - interval '1 day') to %L with csv header$body$, 		
		file_path || '_' || to_char(now(), 'YYYYMMDD_HH24MI') || '.csv'
	);
end;
$main$ language plpgsql;


--5. Установите планировщик pg_cron на 3:00 ночи.
select cron.schedule(
'export_usa',			--имя задания
'0 3 * * *', 			--Расписание (0 минут, 3 часа, каждый день)
--'example_db',         --имя бд
$$SELECT export_users_audit('/tmp/users_audit_export')$$	--вызов функции выгрузки в csv
);


select date_trunc('day', NOW() - interval '1 day')

--Критерии сдачи задания:
/*

--Крон настроен и его видно в cron.job
SELECT jobid, jobname FROM cron.job;		
--2	export_usa

--Файл сохраняется в docker (делал расписание на каждую минуту, чтоб проверить)
root@046c9fc68cf2:/# ls /tmp/users_audit_export_*.csv
/tmp/users_audit_export_20260418_1934.csv  /tmp/users_audit_export_20260418_1935.csv
 
cat /tmp/users_audit_export_20260418_1934.csv
1,1,2026-04-18 20:43:55.799045,user,name,ivan,ivan2
2,1,2026-04-18 20:43:55.799045,user,email,ivan@gmail.com,ivan2@gmail.com

Создана функция логирования изменений и к ней прикручен триггер  --да

Корректно оформлен репозиторий. Должен лежать только 1 SQL скрипт-полотно со всеми вашими командами. --да

*/








--Секция для себя, насчет работы с pg_cron

--список задач на расписании
SELECT jobid, jobname FROM cron.job;

--Проверка выполнения задач (job history)
SELECT 
    jobid, 
    status, 
    return_message, 
    start_time, 
    end_time 
FROM cron.job_run_details 
ORDER BY start_time DESC 
LIMIT 10;

--актуальный статус по каждой задаче (задача + последний запуск, если есть)
SELECT 
    j.jobid, 
    j.jobname, 
    j.schedule, 
    d.status, 
    d.start_time, 
    d.return_message
FROM cron.job j
LEFT JOIN LATERAL (
    SELECT status, start_time, return_message 
    FROM cron.job_run_details 
    WHERE jobid = j.jobid 
    ORDER BY start_time DESC 
    LIMIT 1
) d ON true;



-- простая проверка, что все работает, просто меняем временно расписание на каждую минуту

-- Создадим тестовую таблицу, если её нет
CREATE TABLE IF NOT EXISTS test_log (ts timestamp);

-- Ставим задачу на "каждую минуту"
SELECT cron.schedule(
    'test-every-minute', 
    '* * * * *', 
    'INSERT INTO test_log VALUES (now())'
);

select * from test_log;  --каждую минуту здесь появляется свежая запись
 

--Как удалить задачу из cron
SELECT cron.unschedule('daily-vacuum');		--по имени
SELECT cron.unschedule(1); 					--по jobid (искать в cron.job)

--изменить расписание существующей задачи:
SELECT cron.schedule('my_task', '0 * * * *', 'DELETE FROM logs'); 	--будет upsert, работает, если задано имя задачи (предпочтительный способ)
SELECT cron.schedule('0 * * * *', 'DELETE FROM logs');   			--без имени будет каждый раз создаваться новая таска. Тут или прямой апдейт cron.job или drop/create 
