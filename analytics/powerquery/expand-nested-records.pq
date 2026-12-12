// Flattens every nested record in a table, however deep: power.current_power.value, power.current_power.unit, ...
// The older delivery expanded its nested telemetry with one Table.ExpandRecordColumn step per record, thirty fields
// typed by hand. This does the same in one function, and it runs on its own: the sample below is made up.
//
// Know the trade: the columns follow the data. When a device adds a field, the query grows a column, but a semantic model
// keeps the columns it was saved with. For a report, finish with Table.SelectColumns and an explicit list.
//
// Paste into a blank query (Advanced Editor). Run in the Power BI service on 2026-12-12, on the sample below.
let
    ExpandRecords = (input as table) as table =>
        let
            IsRecordColumn = (name as text) as logical =>
                List.AnyTrue(List.Transform(Table.Column(input, name), each _ is record)),
            RecordColumns = List.Select(Table.ColumnNames(input), IsRecordColumn),
            ExpandOne = (state as table, name as text) as table =>
                let
                    Records = List.Select(Table.Column(state, name), each _ is record),
                    Fields = List.Distinct(List.Combine(List.Transform(Records, Record.FieldNames)))
                in
                    Table.ExpandRecordColumn(state, name, Fields, List.Transform(Fields, each name & "." & _)),
            Expanded = List.Accumulate(RecordColumns, input, ExpandOne)
        in
            if List.IsEmpty(RecordColumns) then input else @ExpandRecords(Expanded),

    // The shape the older delivery stored: every metric a record with its value, unit and timestamp.
    Metric = (value as number, unit as text) as record => [value = value, unit = unit],
    Sample = Table.FromRecords({
        [timestamp = "2026-12-11T12:00:00.000Z", site = [id = "site01"], power = [current_power = Metric(96000, "W")], energy = [daily_generation = Metric(61.5, "kWh")]],
        [timestamp = "2026-12-11T12:01:00.000Z", site = [id = "site01"], power = [current_power = Metric(97250, "W")], energy = [daily_generation = Metric(63.1, "kWh")]]
    }),
    Result = ExpandRecords(Sample)
in
    Result
