import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/core/widgets/barcode_scanner_dialog.dart';

void main(){
 testWidgets('barcode reader Enter preserves leading zeroes without a camera',(tester)async{
   String? value;
   await tester.pumpWidget(MaterialApp(home:Builder(builder:(context)=>Scaffold(body:TextButton(
     onPressed:() async {value=await showDialog<String>(context:context,builder:(_)=>const BarcodeScannerDialog());},
     child:const Text('scan'))))));
   await tester.tap(find.text('scan'));
   await tester.pumpAndSettle();
   await tester.enterText(find.byType(TextField),'001234');
   await tester.testTextInput.receiveAction(TextInputAction.done);
   await tester.pumpAndSettle();
   expect(value,'001234');
 });
}