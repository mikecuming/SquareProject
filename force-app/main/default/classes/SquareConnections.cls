global with sharing class SquareConnections extends VisualEditor.DynamicPickList {

    // Required by the abstract base class in some API versions
    global override VisualEditor.DataRow getDefaultValue() {
        // No forced default. Return blank so the LWC config shows "-- Select --"
        return new VisualEditor.DataRow('-- Select --', '');
    }

    global override VisualEditor.DynamicPickListRows getValues() {

        List<Square_Connection__c> conns = [
            SELECT Id, Name
            FROM Square_Connection__c
            WHERE Status__c = 'Active'
            ORDER BY Name
        ];

        VisualEditor.DynamicPickListRows rows = new VisualEditor.DynamicPickListRows();

        // First row = placeholder
        rows.addRow(new VisualEditor.DataRow('-- Select --', ''));

        for (Square_Connection__c c : conns) {
            rows.addRow(new VisualEditor.DataRow(c.Name, String.valueOf(c.Id)));
        }

        return rows;
    }
}
