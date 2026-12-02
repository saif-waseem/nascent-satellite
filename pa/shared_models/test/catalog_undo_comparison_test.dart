import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';

void main(){
 test('undo tolerates database JSON ordering and numeric formatting only',(){
   final edit={'name':'product','expected':{'variants':[{'size':'M','price':12.0}]},'restore':{'variants':[]}};
   final saved={'variants':[{'price':12,'size':'M'}]};
   expect(CatalogUndo.restore(saved,edit)['variants'],isEmpty);
   expect(()=>CatalogUndo.restore({'variants':[{'price':13,'size':'M'}]},edit),throwsStateError);
 });
}
