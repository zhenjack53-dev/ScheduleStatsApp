App({
  onLaunch() {
    if (!wx.cloud) {
      console.error('请使用 2.2.3 或以上的基础库以使用云能力');
    } else {
      wx.cloud.init({
        env: 'orangemoon-d7g6glc90e6e0e80c',
        traceUser: true
      });
    }
  }
});
