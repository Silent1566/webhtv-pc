package android.widget;

/**
 * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。
 * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。
 */
public class AbsListView extends android.widget.AdapterView implements android.widget.Filter$FilterListener, android.text.TextWatcher, android.view.ViewTreeObserver$OnGlobalLayoutListener, android.view.ViewTreeObserver$OnTouchModeChangeListener {
    public AbsListView(android.content.Context p0, android.util.AttributeSet p1, int p2, int p3) { super(p0, p1, p2, p3); }
    public AbsListView(android.content.Context p0, android.util.AttributeSet p1, int p2) { super(p0, p1, p2); }
    public AbsListView(android.content.Context p0, android.util.AttributeSet p1) { super(p0, p1); }
    public AbsListView(android.content.Context p0) { super(p0); }
    public android.widget.Adapter getAdapter() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#getAdapter"); }
    public void setAdapter(android.widget.Adapter p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#setAdapter"); }
    public void setSelection(int p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#setSelection"); }
    public android.view.View getSelectedView() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#getSelectedView"); }
    protected void onLayout(boolean p0, int p1, int p2, int p3, int p4) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onLayout"); }
    public void onFilterComplete(int p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onFilterComplete"); }
    public void onTextChanged(java.lang.CharSequence p0, int p1, int p2, int p3) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onTextChanged"); }
    public void afterTextChanged(android.text.Editable p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#afterTextChanged"); }
    public void beforeTextChanged(java.lang.CharSequence p0, int p1, int p2, int p3) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#beforeTextChanged"); }
    public void onGlobalLayout() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onGlobalLayout"); }
    public void onTouchModeChanged(boolean p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onTouchModeChanged"); }
    public void addView(android.view.View p0, android.view.ViewGroup.LayoutParams p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#addView"); }
    public void removeView(android.view.View p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#removeView"); }
    public void updateViewLayout(android.view.View p0, android.view.ViewGroup.LayoutParams p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#updateViewLayout"); }
    public android.view.ViewParent getParent() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#getParent"); }
    public boolean onNestedFling(android.view.View p0, float p1, float p2, boolean p3) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onNestedFling"); }
    public void onNestedScroll(android.view.View p0, int p1, int p2, int p3, int p4) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onNestedScroll"); }
    public void onNestedScrollAccepted(android.view.View p0, android.view.View p1, int p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onNestedScrollAccepted"); }
    public boolean onStartNestedScroll(android.view.View p0, android.view.View p1, int p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onStartNestedScroll"); }
    public void requestDisallowInterceptTouchEvent(boolean p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#requestDisallowInterceptTouchEvent"); }
    public boolean showContextMenuForChild(android.view.View p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#showContextMenuForChild"); }
    public boolean showContextMenuForChild(android.view.View p0, float p1, float p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#showContextMenuForChild"); }
    public void bringChildToFront(android.view.View p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#bringChildToFront"); }
    public void childDrawableStateChanged(android.view.View p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#childDrawableStateChanged"); }
    public void childHasTransientStateChanged(android.view.View p0, boolean p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#childHasTransientStateChanged"); }
    public void clearChildFocus(android.view.View p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#clearChildFocus"); }
    public void focusableViewAvailable(android.view.View p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#focusableViewAvailable"); }
    public boolean getChildVisibleRect(android.view.View p0, android.graphics.Rect p1, android.graphics.Point p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#getChildVisibleRect"); }
    public void invalidateChild(android.view.View p0, android.graphics.Rect p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#invalidateChild"); }
    public android.view.ViewParent invalidateChildInParent(int[] p0, android.graphics.Rect p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#invalidateChildInParent"); }
    public void notifySubtreeAccessibilityStateChanged(android.view.View p0, android.view.View p1, int p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#notifySubtreeAccessibilityStateChanged"); }
    public boolean onNestedPreFling(android.view.View p0, float p1, float p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onNestedPreFling"); }
    public boolean onNestedPrePerformAccessibilityAction(android.view.View p0, int p1, android.os.Bundle p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onNestedPrePerformAccessibilityAction"); }
    public void onNestedPreScroll(android.view.View p0, int p1, int p2, int[] p3) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onNestedPreScroll"); }
    public void onStopNestedScroll(android.view.View p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onStopNestedScroll"); }
    public void recomputeViewAttributes(android.view.View p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#recomputeViewAttributes"); }
    public void requestChildFocus(android.view.View p0, android.view.View p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#requestChildFocus"); }
    public boolean requestSendAccessibilityEvent(android.view.View p0, android.view.accessibility.AccessibilityEvent p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#requestSendAccessibilityEvent"); }
    public void requestTransparentRegion(android.view.View p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#requestTransparentRegion"); }
    public android.view.ActionMode startActionModeForChild(android.view.View p0, android.view.ActionMode$Callback p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#startActionModeForChild"); }
    public android.view.ActionMode startActionModeForChild(android.view.View p0, android.view.ActionMode$Callback p1, int p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#startActionModeForChild"); }
    public boolean canResolveLayoutDirection() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#canResolveLayoutDirection"); }
    public boolean canResolveTextAlignment() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#canResolveTextAlignment"); }
    public boolean canResolveTextDirection() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#canResolveTextDirection"); }
    public void createContextMenu(android.view.ContextMenu p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#createContextMenu"); }
    public android.view.View focusSearch(android.view.View p0, int p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#focusSearch"); }
    public int getLayoutDirection() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#getLayoutDirection"); }
    public android.view.ViewParent getParentForAccessibility() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#getParentForAccessibility"); }
    public int getTextAlignment() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#getTextAlignment"); }
    public int getTextDirection() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#getTextDirection"); }
    public boolean isLayoutDirectionResolved() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#isLayoutDirectionResolved"); }
    public boolean isLayoutRequested() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#isLayoutRequested"); }
    public boolean isTextAlignmentResolved() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#isTextAlignmentResolved"); }
    public boolean isTextDirectionResolved() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#isTextDirectionResolved"); }
    public android.view.View keyboardNavigationClusterSearch(android.view.View p0, int p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#keyboardNavigationClusterSearch"); }
    public void requestFitSystemWindows() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#requestFitSystemWindows"); }
    public void requestLayout() { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#requestLayout"); }
    public boolean requestChildRectangleOnScreen(android.view.View p0, android.graphics.Rect p1, boolean p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#requestChildRectangleOnScreen"); }
    public void sendAccessibilityEventUnchecked(android.view.accessibility.AccessibilityEvent p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#sendAccessibilityEventUnchecked"); }
    public void sendAccessibilityEvent(int p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#sendAccessibilityEvent"); }
    public void invalidateDrawable(android.graphics.drawable.Drawable p0) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#invalidateDrawable"); }
    public void scheduleDrawable(android.graphics.drawable.Drawable p0, java.lang.Runnable p1, long p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#scheduleDrawable"); }
    public void unscheduleDrawable(android.graphics.drawable.Drawable p0, java.lang.Runnable p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#unscheduleDrawable"); }
    public boolean onKeyDown(int p0, android.view.KeyEvent p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onKeyDown"); }
    public boolean onKeyLongPress(int p0, android.view.KeyEvent p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onKeyLongPress"); }
    public boolean onKeyMultiple(int p0, int p1, android.view.KeyEvent p2) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onKeyMultiple"); }
    public boolean onKeyUp(int p0, android.view.KeyEvent p1) { throw new UnsupportedOperationException("Android UI/系统服务在桌面端不存在：AbsListView#onKeyUp"); }
}
