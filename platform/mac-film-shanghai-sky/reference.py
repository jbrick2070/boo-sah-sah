"""Independent double-precision source-formula fixtures for the Shanghai insert."""
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent.parent/'mac-film-sanctuary'))
import reference as source

if __name__=='__main__':
 for d in ((.1,.5,.8),(-.3,-.15,.93),(0,1,0),(-.85,.2,-.45),(-.6,.02,.8),(.6,.02,.8)):
  print('sky',d,*(f'{v:.9f}' for v in source.sky(d)))
 for d,t in (((.1,.5,.8),82),((.4,.2,.8),84),((-.3,.3,.9),89),((0,-.5,1),86)):
  print('cloud',d,t,*(f'{v:.9f}' for v in source.night_cloud(d,t-36)))
