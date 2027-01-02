# Russian glossary for module descriptions

The agreed Russian words for the module descriptions in the code store. The
descriptions are written for a service-centre technician, like the help, so
`LOCALIZATION.md` applies in full: the trade's word where Russian has a settled
one, the English term where it has none, an explanation instead of an invented
name, and a text of its own instead of a calque.

A term is used as this file gives it in every description. A word not here is
taken from the Russian help and strings before a new one is made up, and a new
one is added here first. A compound follows its head word: once «батарея» is
chosen, a battery pack is «блок батареи», never «блок аккумулятора».

## Section headings

Translated once as interface strings, identical in every description.

| English | Russian |
|---|---|
| What it is | Что это |
| What it does | Что делает |
| Execution flow | Порядок работы |
| Interactions | Взаимодействие |
| Inside the module | Устройство модуля |
| Failures | Неисправности |
| Known problems | Известные проблемы |
| Terms | Термины |

"Known problems" lists the module's own flaws (a wait without a time limit, a
write not read back), not the faults of a board, which are under «Неисправности».
The user chose «Известные проблемы» on 2026-12-30.

## Fixed phrases of a description

| English | Russian |
|---|---|
| This is inferred: … | Установлено по косвенным признакам: … |
| Reviewed in: <board> | Разбор выполнен по прошивке: <board> |

## Words already settled elsewhere

| English | Russian |
|---|---|
| embedded controller, EC | EC-контроллер; spelled out (embedded controller) only at first mention |
| the chip (meaning the EC) | EC-контроллер, not «микросхема»; «микросхема» stays for other chips (the user, 2026-12-30) |
| flash chip | чип памяти |
| click | клик, кликнуть; never «щелчок» |
| the user | пользователь |
| watchdog | сторожевой таймер |
| event log | журнал событий |
| host flags | флаги хоста |
| start (of the EC) | запуск |
| power-on of the board | включение |
| power sequence (power-on) | последовательность включения |
| backup copy | резервная копия |
| boot stage (the EC's start program) | загрузчик (boot stage) at first mention, then загрузчик; «программа начального запуска» where it is described, not named |
| signature, descriptor | сигнатура, дескриптор |

## EC firmware

| English | Russian | Note |
|---|---|---|
| host | хост | the PCH/CPU side that talks to the EC |
| host interface | интерфейс с хостом | |
| host command | команда хоста | |
| EC RAM | EC RAM | kept, as in the help |
| register | регистр | |
| interrupt | прерывание | |
| interrupt handler | обработчик прерывания | |
| handler | обработчик | |
| main loop | главный цикл | |
| task | задача | |
| timer tick | тик таймера | |
| state machine | конечный автомат | |
| flag | флаг | |
| event | событие | |
| queue | очередь | |
| polling | опрос | |
| step | шаг | |
| pin | вывод | «вывод GPIO», «вывод GPA0»; not «пин» |
| level (of a pin) | уровень: высокий, низкий | |
| pull-up | подтяжка к питанию | |
| debounce | подавление дребезга | |
| rail | линия питания | not «шина питания» |
| standby (EC standby) | дежурный режим | |
| standby power | дежурное питание | |
| Power Good | сигнал Power Good | kept |
| adapter | адаптер питания, then адаптер | not «блок питания» |
| battery | батарея | not «аккумулятор» |
| battery pack | блок батареи | |
| battery gauge | контроллер уровня заряда батареи | the fuel-gauge chip in the pack |
| battery level, charge | уровень заряда батареи | |
| battery charger (chip) | контроллер заряда | |
| sensor | датчик | |
| thermal sensor | датчик температуры | |
| fan table | таблица оборотов вентилятора | |
| PWM | ШИМ | never spelled out: a trade term (the user, 2026-12-30) |
| ADC | АЦП | never spelled out: a trade term (the user, 2026-12-30); «канал АЦП», not «вход измерения напряжения» |
| duty cycle | коэффициент заполнения | not «скважность», which is the inverse quantity |
| tachometer | датчик оборотов | |
| throttling | троттлинг | PROCHOT kept |
| throttle signal | сигнал троттлинга | |
| lid | крышка | |
| wake | пробуждение | |
| keyboard scan | опрос клавиатурной матрицы | |
| keyboard controller | контроллер клавиатуры (8042) | |
| mailbox | mailbox | a shared register area for messages; not «почтовый ящик» |
| query (ACPI) | запрос (query) | `_Qxx` kept |
| always-on rails | линии дежурного питания; «постоянно включённые линии дежурного питания» where a text sets them against standby rails | |
| standby rails | линии дежурного питания | |
| thermal trip | аварийное отключение по перегреву (thermal trip) at first mention | not «тепловое отключение» |
| flash mode | режим прошивки | not «режим флеш-памяти» |
| flash tool | программа прошивки; flash-tool loop: цикл прошивки | not «программатор», which is an external device |
| hour meter | счётчик часов работы | not «моточасы» |
| sideband (AMD SB-TSI, SB-RMI) | служебный интерфейс (sideband) | not «побочный канал» |
| parser (of host commands) | обработчик команд | not «разборщик» |
| task slot | слот задачи | |
| patch bundle | пакет патча | |
| I/O expander | расширитель ввода-вывода | |
| remote diode | выносной диод | |
| ring queue | кольцевая очередь | |
| rpm | об/мин | |
| On the bench: (in a list item) | При диагностике: | |
| barrel adapter | адаптер питания в круглом разъёме, then адаптер; «в круглом разъёме» kept where it is set against USB-C | where the English says the plug can be round or rectangular (Lenovo): адаптер со штекером Lenovo, explained as «адаптер, подключённый к собственному гнезду питания платы (не USB-C)» |
| PD patch | патч PD, патч прошивки (контроллера PD) | |
| strap (pin) | вывод конфигурации (strap); board-ID strap: вывод-перемычка идентификатора платы | |
| learn mode (charger) | режим калибровки (learn mode) | |
| power contract (USB-C PD) | контракт питания | |
| attention line | линия запроса | |
| token (one-shot, kept in flash) | маркер | |
| part numbers not checked | маркировка микросхем не проверялась | not «типы микросхем не сверялись» |
| thermistor | термистор | not «терморезистор» |
| points of the design (that look like a fault) | особенности реализации | not «особенности устройства», read as a device |
| smart battery | интеллектуальная батарея | |
| input latch | входная защёлка | |
| debug output | отладочные сообщения; «в отладочных сообщениях выводится …» | not «отладочный вывод»: «вывод» is a pin |
| settings record | запись настроек | the stored block; saving it is «сохранение настроек во флеш-память» |
| packet command | пакетная команда | |
| eSPI virtual wire | виртуальный сигнал eSPI | |
| event dispatcher | диспетчер событий | not «обработчик» |
| (inference) | (заключение по коду), (по косвенному признаку) | never «вывод по коду»: «вывод» is a pin |

Kept in English in every language: S0, S3, S4, S5, G3; ACPI, SCI, SMI; SMBus,
eSPI, LPC, PMC; GPIO; SHA-256, RSA, ECDSA, AES; register and pin names
(GPA0, PROCHOT, PWRBTN).

The sleep states are named by their letters; where a reader needs the meaning,
it is added once: S0 (работа), S3 (сон), S5 (выключено), G3 (полное
обесточивание).

Abbreviations (the user, 2026-12-30). Common ones stay bare and are never
spelled out: АЦП, ШИМ, SMBus, GPIO, SPI, PCIe, USB, ACPI and the like. Narrow
ones are spelled out at first mention: PMC, ETWD, UCSI, a vendor's names for
its blocks. DXE, PEI and SMM are spelled out at first mention too.
