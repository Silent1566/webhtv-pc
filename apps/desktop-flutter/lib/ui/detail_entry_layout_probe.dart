import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../services/detail_entry_trace.dart';

class DetailEntryLayoutProbe extends SingleChildRenderObjectWidget {
  const DetailEntryLayoutProbe({super.key, required this.trace, required super.child});

  final DetailEntryTrace trace;

  @override
  RenderObject createRenderObject(BuildContext context) => DetailEntryLayoutRenderBox(trace);

  @override
  void updateRenderObject(BuildContext context, covariant DetailEntryLayoutRenderBox renderObject) {
    renderObject.trace = trace;
  }
}

class DetailEntryLayoutRenderBox extends RenderProxyBox {
  DetailEntryLayoutRenderBox(this.trace);
  DetailEntryTrace trace;

  @override
  void performLayout() {
    trace.measureFirstBuild(DetailEntryWork.detailLayout, super.performLayout);
  }
}
